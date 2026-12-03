// DynamoDB-backed scan store and SQS-backed job queue.
// Same interface as the in-memory versions in store.js, so routes don't change.
// Table layout and record fields: docs/contracts.md "Scan record (DynamoDB)".
import crypto from 'node:crypto';
import { PutCommand, QueryCommand, ScanCommand, UpdateCommand } from '@aws-sdk/lib-dynamodb';
import { GetQueueAttributesCommand, SendMessageCommand } from '@aws-sdk/client-sqs';

const HISTORY_LIMIT = 20;
const PAGE_SIZE = 25;
// Every scan record carries feed = FEED, so the RECENT_INDEX (partition key feed,
// sort key scanId) lists all repos' scans newest first in one query.
export const FEED = 'all';
export const RECENT_INDEX = 'recent';
export const RECENT_MAX = 100;

export const createDynamoStore = ({ ddb, tableName }) => {
  if (!tableName) throw new Error('TABLE_NAME is required');

  // Newest-first query on one repo (scanIds sort chronologically).
  const query = (repo, extra = {}) => ddb.send(new QueryCommand({
    TableName: tableName,
    KeyConditionExpression: '#repo = :repo',
    ExpressionAttributeNames: { '#repo': 'repo', ...extra.names },
    ExpressionAttributeValues: { ':repo': repo, ...extra.values },
    ScanIndexForward: false,
    ...extra.params,
  }));

  return {
    async createScan(repo) {
      const requestedAt = new Date().toISOString();
      const scan = {
        repo,
        scanId: `${requestedAt}_${crypto.randomBytes(3).toString('hex')}`,
        status: 'queued',
        requestedAt,
        feed: FEED,
      };
      await ddb.send(new PutCommand({
        TableName: tableName,
        Item: scan,
        // Never overwrite an existing record on an id collision.
        ConditionExpression: 'attribute_not_exists(scanId)',
      }));
      return scan;
    },

    async getLatest(repo) {
      const { Items = [] } = await query(repo, { params: { Limit: 1 } });
      return Items[0] ?? null;
    },

    // DynamoDB applies Limit BEFORE a FilterExpression, so "Limit 1 + filter"
    // can miss a complete scan behind newer queued ones. Page through instead.
    async getLatestComplete(repo) {
      let ExclusiveStartKey;
      do {
        const page = await query(repo, {
          names: { '#status': 'status' }, // status is a DynamoDB reserved word
          values: { ':complete': 'complete' },
          params: { FilterExpression: '#status = :complete', Limit: PAGE_SIZE, ExclusiveStartKey },
        });
        if (page.Items?.length) return page.Items[0];
        ExclusiveStartKey = page.LastEvaluatedKey;
      } while (ExclusiveStartKey);
      return null;
    },

    async getHistory(repo) {
      const { Items = [] } = await query(repo, { params: { Limit: HISTORY_LIMIT } });
      return Items;
    },

    // Newest scans across all repos (GET /scans/recent), from the RECENT_INDEX.
    async listRecent(limit = 20) {
      const Limit = Math.min(Math.max(1, limit), RECENT_MAX);
      try {
        const { Items = [] } = await ddb.send(new QueryCommand({
          TableName: tableName,
          IndexName: RECENT_INDEX,
          KeyConditionExpression: '#feed = :feed',
          ExpressionAttributeNames: { '#feed': 'feed' },
          ExpressionAttributeValues: { ':feed': FEED },
          ScanIndexForward: false,
          Limit,
        }));
        return Items;
      } catch (error) {
        // A table created before the index existed (an old local emulator volume).
        // Fall back to a full scan so the page still works; fine at demo size.
        if (error.name !== 'ValidationException' && error.name !== 'ResourceNotFoundException') throw error;
        const items = [];
        let ExclusiveStartKey;
        do {
          const page = await ddb.send(new ScanCommand({ TableName: tableName, ExclusiveStartKey }));
          items.push(...(page.Items ?? []));
          ExclusiveStartKey = page.LastEvaluatedKey;
        } while (ExclusiveStartKey && items.length < 1000);
        return items.sort((a, b) => b.scanId.localeCompare(a.scanId)).slice(0, Limit);
      }
    },

    // Used by the worker (running -> complete | failed) and by the API when queueing fails.
    // Only updates a record that exists; returns null otherwise.
    async updateScan(repo, scanId, fields) {
      const entries = Object.entries(fields).filter(([key]) => key !== 'repo' && key !== 'scanId');
      if (!entries.length) throw new Error('updateScan needs at least one field');
      const names = {};
      const values = {};
      const sets = entries.map(([key, value], i) => {
        names[`#f${i}`] = key;
        values[`:v${i}`] = value;
        return `#f${i} = :v${i}`;
      });
      try {
        const { Attributes } = await ddb.send(new UpdateCommand({
          TableName: tableName,
          Key: { repo, scanId },
          UpdateExpression: `SET ${sets.join(', ')}`,
          ConditionExpression: 'attribute_exists(scanId)',
          ExpressionAttributeNames: names,
          ExpressionAttributeValues: values,
          ReturnValues: 'ALL_NEW',
        }));
        return Attributes;
      } catch (error) {
        if (error.name === 'ConditionalCheckFailedException') return null;
        throw error;
      }
    },
  };
};

export const createSqsQueue = ({ sqs, queueUrl }) => {
  if (!queueUrl) throw new Error('QUEUE_URL is required');
  return {
    async send(message) {
      await sqs.send(new SendMessageCommand({ QueueUrl: queueUrl, MessageBody: JSON.stringify(message) }));
    },
    // Jobs waiting to be picked up, and jobs a worker is processing now (GET /status).
    async stats() {
      const { Attributes = {} } = await sqs.send(new GetQueueAttributesCommand({
        QueueUrl: queueUrl,
        AttributeNames: ['ApproximateNumberOfMessages', 'ApproximateNumberOfMessagesNotVisible'],
      }));
      return {
        waiting: Number(Attributes.ApproximateNumberOfMessages ?? 0),
        inFlight: Number(Attributes.ApproximateNumberOfMessagesNotVisible ?? 0),
      };
    },
  };
};

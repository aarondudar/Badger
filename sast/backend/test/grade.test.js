import test from 'node:test';
import assert from 'node:assert/strict';

import {
  SEVERITY_WEIGHTS,
  computeScore,
  letterGrade,
} from '../grading/grade.js';

test('uses the expected severity weights', () => {
  assert.deepEqual(SEVERITY_WEIGHTS, {
    critical: 25,
    high: 10,
    medium: 4,
    low: 1,
  });
});

test('returns 100 for zero vulnerabilities', () => {
  assert.equal(computeScore({}, 1), 100);
});

test('calculates weighted risk per scanned file', () => {
  assert.equal(
    computeScore({
      critical: 1,
      high: 2,
      medium: 3,
      low: 4,
    }, 2),
    70
  );
});

test('normalizes risk by repository size', () => {
  assert.equal(
    computeScore({ high: 65, medium: 98, low: 3 }, 26),
    60
  );

  assert.equal(
    computeScore({ high: 362, medium: 1989, low: 1 }, 473),
    76
  );
});

test('does not allow scores below zero', () => {
  assert.equal(computeScore({ critical: 10 }, 1), 0);
});

test('rejects invalid vulnerability counts', () => {
  assert.throws(
    () => computeScore({ high: -1 }, 1),
    TypeError
  );
});

test('requires a positive integer number of scanned files', () => {
  assert.throws(() => computeScore({}, 0), TypeError);
  assert.throws(() => computeScore({}, -1), TypeError);
  assert.throws(() => computeScore({}, 1.5), TypeError);
  assert.throws(() => computeScore({}), TypeError);
});

test('assigns the correct letter grades', () => {
  assert.equal(letterGrade(90), 'A');
  assert.equal(letterGrade(80), 'B');
  assert.equal(letterGrade(70), 'C');
  assert.equal(letterGrade(60), 'D');
  assert.equal(letterGrade(59), 'F');
});

test('returns N/A for a null score', () => {
  assert.equal(letterGrade(null), 'N/A');
});

test('rejects scores outside the valid range', () => {
  assert.throws(() => letterGrade(101), RangeError);
  assert.throws(() => letterGrade(-1), RangeError);
});

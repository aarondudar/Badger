// API base: same origin by default (local dev, docker compose). On AWS the deploy sets
// window.BADGER_API to the load balancer's URL before this script runs (infra/product/web.tf).
const API = (window.BADGER_API || "").replace(/\/$/, "");
const POLL_MS = 2500;
const MAX_POLLS = 120; // ~5 minutes
const REFRESH_MS = 15000;
const TABLE_ROWS = 12;

const $ = (id) => document.getElementById(id);
// All text from the API goes in through textContent, never innerHTML.
const el = (tag, props = {}, ...children) => {
  const node = Object.assign(document.createElement(tag), props);
  node.append(...children);
  return node;
};

// Grade -> colours, badger mood and verdict. A/B thumbs up, C and N/A shrug, D/F thumbs down.
const TONE = {
  A: {
    fg: "#1f7a45",
    bg: "#e6f4ea",
    mood: "up",
    verdict: "Looking good. Thumbs up from the badger.",
  },
  B: {
    fg: "#3d7a1c",
    bg: "#eef6e4",
    mood: "up",
    verdict: "Solid, with a few things to tidy up.",
  },
  C: {
    fg: "#7a5800",
    bg: "#fdf3d6",
    mood: "shrug",
    verdict: "Middle of the road. Worth a closer look.",
  },
  D: {
    fg: "#a84a00",
    bg: "#fde9d9",
    mood: "down",
    verdict: "Several risky patterns. Fix the high ones first.",
  },
  F: {
    fg: "#a51f1f",
    bg: "#fde8e8",
    mood: "down",
    verdict: "Thumbs down. High-severity findings need fixing.",
  },
  "N/A": {
    fg: "#4f5663",
    bg: "#eef1f5",
    mood: "shrug",
    verdict: "No JavaScript or TypeScript files to grade.",
  },
};
const STATUS = {
  queued: { bg: "#eef1f5", fg: "#3b414b", label: "Queued" },
  running: { bg: "#e8effc", fg: "#1e4496", label: "Scanning" },
  complete: { bg: "#e6f4ea", fg: "#1e6b3a", label: "Complete" },
  failed: { bg: "#fde8e8", fg: "#9b1c1c", label: "Failed" },
};

let recent = [];
let selectedId = null;
let polling = null;

const getJson = async (path, options) => {
  const response = await fetch(`${API}${path}`, options);
  let body = {};
  try {
    body = await response.json();
  } catch {
    /* not JSON */
  }
  if (!response.ok)
    throw new Error(body.error || `Request failed (${response.status})`);
  return body;
};

const ago = (iso) => {
  if (!iso) return "–";
  const s = Math.max(0, (Date.now() - Date.parse(iso)) / 1000);
  if (s < 45) return "just now";
  if (s < 3600) return `${Math.round(s / 60)} min ago`;
  if (s < 86400) return `${Math.round(s / 3600)} hr ago`;
  return `${Math.round(s / 86400)} d ago`;
};
const seconds = (scan) =>
  (Date.parse(scan.completedAt) - Date.parse(scan.requestedAt)) / 1000;
const stopPolling = () => {
  clearTimeout(polling);
  polling = null;
};

// ---------- Result card ----------

const setMood = (mood) => {
  // SVG elements have no .hidden property, so set the attribute itself.
  document
    .querySelectorAll(".mascot svg")
    .forEach((svg) =>
      svg.toggleAttribute("hidden", svg.dataset.mood !== mood),
    );
};

const showScan = (scan) => {
  selectedId = scan?.scanId ?? null;
  renderRows();
  if (!scan) return;
  $("result-repo").textContent = scan.repo;
  const chips = $("result-chips");
  chips.replaceChildren();

  if (scan.status === "complete") {
    const tone = TONE[scan.grade] ?? TONE["N/A"];
    setMood(tone.mood);
    $("result-grade").textContent = scan.grade;
    $("result-grade").style.color = tone.fg;
    $("result-score").textContent =
      typeof scan.score === "number"
        ? `score ${scan.score} / 100`
        : "no score";
    $("result-verdict").textContent = tone.verdict;
    $("result-verdict").style.color = tone.fg;
    const c = scan.counts ?? { high: 0, medium: 0, low: 0 };
    chips.append(
      el("span", {
        className: "chip",
        textContent: `${c.high} high`,
        style: "background: var(--red-tint); color: var(--red)",
      }),
      el("span", {
        className: "chip",
        textContent: `${c.medium} medium`,
        style: "background: var(--amber-tint); color: var(--amber)",
      }),
      el("span", { className: "chip", textContent: `${c.low} low` }),
      el("span", {
        className: "chip",
        textContent: `${scan.jsFilesScanned ?? 0} JS files`,
      }),
    );
    if (scan.completedAt)
      chips.append(
        el("span", {
          className: "chip",
          textContent: `${seconds(scan).toFixed(1)} s`,
        }),
      );
  } else {
    setMood("shrug");
    const failed = scan.status === "failed";
    $("result-grade").textContent = failed ? "!" : "…";
    $("result-grade").style.color = failed ? "#a51f1f" : "#4f5663";
    $("result-score").textContent =
      STATUS[scan.status]?.label ?? scan.status;
    $("result-verdict").textContent = failed
      ? scan.error || "The scan failed. Try again."
      : "Scanning. The badger is reading the code.";
    $("result-verdict").style.color = failed ? "#a51f1f" : "#4f5663";
  }

  const badgeUrl = new URL(`${API}/badge/${scan.repo}`, location.href)
    .href;
  const badge = $("result-badge");
  // The badge is cached for 5 minutes; vary the URL by scan and status so this view is always current.
  badge.src = `${badgeUrl}?v=${encodeURIComponent(`${scan.scanId}-${scan.status}`)}`;
  badge.alt = `Badger security badge for ${scan.repo}`;
  badge.hidden = false;
  $("snippet-text").textContent =
    `[![security](${badgeUrl})](https://github.com/${scan.repo})`;
  $("result-snippet").hidden = false;
  $("copy").textContent = "Copy";
};

$("copy").addEventListener("click", async () => {
  try {
    await navigator.clipboard.writeText($("snippet-text").textContent);
    $("copy").textContent = "Copied";
  } catch {
    $("copy").textContent = "Select and copy";
  }
});

// ---------- Scan flow ----------

const setStages = (status) => {
  const order = ["queued", "running", "complete"];
  const at = order.indexOf(status === "failed" ? "running" : status);
  document.querySelectorAll(".stage").forEach((node, i) => {
    node.classList.toggle("done", status === "complete" || at > i);
    node.classList.toggle(
      "now",
      at === i && status !== "complete" && status !== "failed",
    );
    node.classList.toggle("bad", status === "failed" && i === at);
  });
};

const setMessage = (text, isError = false) => {
  $("message").textContent = text;
  $("message").classList.toggle("error", isError);
};

const poll = async (repo, attempt = 0) => {
  try {
    const scan = await getJson(`/grade/${repo}`);
    setStages(scan.status);
    showScan(scan);
    if (scan.status === "complete") {
      stopPolling();
      setMessage(`Graded ${repo}: ${scan.grade}.`);
      refresh();
      return;
    }
    if (scan.status === "failed") {
      stopPolling();
      setMessage(scan.error || "The scan failed.", true);
      refresh();
      return;
    }
    if (attempt >= MAX_POLLS) {
      stopPolling();
      setMessage(
        "Still scanning after 5 minutes. Check Recent scans later.",
        true,
      );
      return;
    }
    setMessage(
      scan.status === "running"
        ? `Scanning ${repo}…`
        : `Queued ${repo}. Waiting for the worker…`,
    );
    polling = setTimeout(() => poll(repo, attempt + 1), POLL_MS);
  } catch (error) {
    stopPolling();
    setMessage(`Could not check the scan: ${error.message}`, true);
  }
};

$("scan-form").addEventListener("submit", async (event) => {
  event.preventDefault();
  stopPolling();
  const button = $("scan-button");
  button.disabled = true;
  setStages(null);
  setMessage("Submitting…");
  try {
    const scan = await getJson("/scan/repo", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ repoUrl: $("repo-url").value.trim() }),
    });
    setStages("queued");
    showScan(scan);
    refresh();
    await poll(scan.repo);
  } catch (error) {
    setMessage(
      error.message === "Failed to fetch"
        ? "Could not reach the Badger API."
        : error.message,
      true,
    );
  } finally {
    button.disabled = false;
  }
});

// ---------- Dashboard ----------

const barChart = (target, columns, emptyText) => {
  const box = $(target);
  if (!columns.length || columns.every((c) => c.total === 0)) {
    box.replaceChildren(
      el("div", { className: "empty-chart", textContent: emptyText }),
    );
    return;
  }
  const max = Math.max(...columns.map((c) => c.total), 1);
  const bars = el("div", {
    className: "bars",
    role: "img",
    ariaLabel: columns.map((c) => c.title).join("; "),
  });
  const labels = el("div", {
    className: "bar-labels",
    ariaHidden: "true",
  });
  for (const c of columns) {
    const stack = el("div", { className: "bar-stack" });
    for (const part of c.parts) {
      if (part.value > 0)
        stack.append(
          el("div", {
            style: `height: ${Math.max(2, (part.value / max) * 150)}px; background: ${part.color}`,
          }),
        );
    }
    if (stack.firstChild)
      stack.firstChild.style.borderRadius = "4px 4px 0 0";
    bars.append(
      el(
        "div",
        { className: "bar-col", title: c.title },
        el("span", { className: "bar-val", textContent: c.valueText }),
        stack,
      ),
    );
    labels.append(el("span", { textContent: c.label, title: c.title }));
  }
  box.replaceChildren(bars, labels);
};

const renderCharts = () => {
  const days = [];
  for (let i = 6; i >= 0; i -= 1) {
    const d = new Date();
    d.setHours(0, 0, 0, 0);
    d.setDate(d.getDate() - i);
    days.push({
      start: d.getTime(),
      end: d.getTime() + 86400000,
      label: d.toLocaleDateString(undefined, { weekday: "short" }),
      ok: 0,
      fail: 0,
    });
  }
  for (const s of recent) {
    const t = Date.parse(s.requestedAt);
    const day = days.find((d) => t >= d.start && t < d.end);
    if (day && s.status === "complete") day.ok += 1;
    if (day && s.status === "failed") day.fail += 1;
  }
  barChart(
    "per-day",
    days.map((d) => ({
      label: d.label,
      total: d.ok + d.fail,
      valueText: String(d.ok + d.fail),
      title: `${d.label}: ${d.ok} complete, ${d.fail} failed`,
      parts: [
        { value: d.fail, color: "var(--orange)" },
        { value: d.ok, color: "var(--blue)" },
      ],
    })),
    "No scans in the last 7 days yet",
  );

  const done = recent
    .filter((s) => s.status === "complete" && s.completedAt)
    .slice(0, 12)
    .reverse();
  barChart(
    "durations",
    done.map((s) => {
      const secs = seconds(s);
      return {
        label: s.repo.split("/")[1],
        total: secs,
        valueText: secs.toFixed(1),
        title: `${s.repo}: ${secs.toFixed(1)} seconds`,
        parts: [{ value: secs, color: "var(--blue)" }],
      };
    }),
    "Scan times appear once scans complete",
  );
};

const renderKpis = () => {
  $("kpi-scans").textContent = recent.length;
  $("kpi-scans-label").textContent =
    recent.length >= 100 ? "Last 100 scans" : "Recent scans";
  const repos = new Set(recent.map((s) => s.repo)).size;
  $("kpi-scans-note").textContent =
    `${repos} ${repos === 1 ? "repo" : "repos"}`;

  const scored = recent.filter(
    (s) => s.status === "complete" && typeof s.score === "number",
  );
  const avg = scored.length
    ? Math.round(
        scored.reduce((sum, s) => sum + s.score, 0) / scored.length,
      )
    : null;
  $("kpi-score").textContent = avg ?? "–";
  // Same thresholds as grading/grade.js.
  const g =
    avg === null
      ? null
      : avg >= 90
        ? "A"
        : avg >= 80
          ? "B"
          : avg >= 70
            ? "C"
            : avg >= 60
              ? "D"
              : "F";
  const tag = $("kpi-score-tag");
  tag.textContent = g ?? "no scores yet";
  tag.style.background = g ? TONE[g].bg : "var(--grey-tint)";
  tag.style.color = g ? TONE[g].fg : "#3b414b";

  const failed = recent.filter((s) => s.status === "failed").length;
  $("kpi-failed").textContent = failed;
  const ftag = $("kpi-failed-tag");
  ftag.textContent = recent.length
    ? `${Math.round((failed / recent.length) * 100)}%`
    : "–";
  ftag.style.background = failed
    ? "var(--red-tint)"
    : "var(--green-tint)";
  ftag.style.color = failed ? "var(--red)" : "var(--green)";

  const last = recent.find((s) => s.status === "complete");
  setSys(
    "sys-last",
    last ? ago(last.completedAt) : "none yet",
    last ? "#1f8a4c" : "#9aa3b2",
  );
};

const renderRows = () => {
  const rows = $("rows");
  if (!recent.length) {
    rows.replaceChildren(
      el("div", {
        className: "table-empty",
        textContent: "No scans yet. Scan a repo to get started.",
      }),
    );
    return;
  }
  rows.replaceChildren(
    ...recent.slice(0, TABLE_ROWS).map((s) => {
      const tone =
        s.status === "complete" ? (TONE[s.grade] ?? TONE["N/A"]) : null;
      const st = STATUS[s.status] ?? STATUS.queued;
      const c = s.counts;
      const pick = el("button", {
        type: "button",
        className: "repo-btn",
        textContent: s.repo,
      });
      pick.addEventListener("click", () => {
        stopPolling();
        setStages(s.status);
        showScan(s);
      });
      return el(
        "div",
        {
          className: `tr${s.scanId === selectedId ? " selected" : ""}`,
          role: "row",
        },
        el("span", { role: "cell" }, pick),
        el(
          "span",
          { role: "cell" },
          el("span", {
            className: "gpill",
            textContent: tone ? s.grade : "–",
            style: tone
              ? `background: ${tone.bg}; color: ${tone.fg}`
              : "background: var(--grey-tint); color: #4f5663",
          }),
        ),
        el("span", {
          role: "cell",
          textContent: typeof s.score === "number" ? s.score : "–",
        }),
        el("span", {
          role: "cell",
          textContent: c ? `${c.high} / ${c.medium} / ${c.low}` : "–",
        }),
        el("span", {
          role: "cell",
          textContent: s.jsFilesScanned ?? "–",
        }),
        el(
          "span",
          { role: "cell" },
          el("span", {
            className: "pill",
            textContent: st.label,
            style: `background: ${st.bg}; color: ${st.fg}`,
          }),
        ),
        el("span", {
          role: "cell",
          className: "muted",
          textContent: ago(s.requestedAt),
          title: s.requestedAt,
        }),
      );
    }),
  );
  $("recent-note").textContent =
    recent.length > TABLE_ROWS
      ? `Newest ${TABLE_ROWS} of ${recent.length}`
      : "Select a repo to see its result";
};

const setSys = (id, text, color) => {
  $(id).textContent = text;
  $(`${id}-dot`).style.background = color;
};

const refreshStatus = async () => {
  const pill = $("api-pill");
  const started = performance.now();
  try {
    const health = await getJson("/health");
    const ms = Math.round(performance.now() - started);
    setSys(
      "sys-api",
      `${health.status === "healthy" ? "Healthy" : health.status} · ${ms} ms`,
      "#1f8a4c",
    );
    pill.textContent = `API connected · ${API ? new URL(API).host : location.host}`;
    pill.style.background = "var(--green-tint)";
    pill.style.color = "var(--green)";
  } catch {
    setSys("sys-api", "Unreachable", "#c62828");
    pill.textContent = "API unreachable";
    pill.style.background = "var(--red-tint)";
    pill.style.color = "var(--red)";
  }
  try {
    const { queue } = await getJson("/status");
    if (!queue) throw new Error("no queue stats");
    $("kpi-queue").textContent = queue.waiting;
    $("kpi-queue-note").textContent =
      `${queue.inFlight} being scanned now`;
    setSys(
      "sys-wait",
      String(queue.waiting),
      queue.waiting > 10 ? "#e8730c" : "#1f8a4c",
    );
    setSys(
      "sys-flight",
      String(queue.inFlight),
      queue.inFlight ? "#2f5fc4" : "#1f8a4c",
    );
  } catch {
    $("kpi-queue").textContent = "–";
    setSys("sys-wait", "unknown", "#9aa3b2");
    setSys("sys-flight", "unknown", "#9aa3b2");
  }
};

const refresh = async () => {
  try {
    recent = (await getJson("/scans/recent?limit=100")).scans;
    renderKpis();
    renderCharts();
    const current = recent.find((s) => s.scanId === selectedId);
    if (current && !polling) showScan(current);
    else if (!selectedId && recent.length)
      showScan(recent.find((s) => s.status === "complete") ?? recent[0]);
    else renderRows();
  } catch (error) {
    $("rows").replaceChildren(
      el("div", {
        className: "table-empty",
        textContent: `Could not load recent scans: ${error.message}`,
      }),
    );
  }
  refreshStatus();
};

$("refresh").addEventListener("click", refresh);
refresh();
setInterval(() => {
  if (document.visibilityState === "visible") refresh();
}, REFRESH_MS);

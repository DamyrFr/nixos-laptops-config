/**
 * Claude Code status line, styled after ../pi/status-footer.ts. Reads the
 * status JSON on stdin, prints one line:
 *
 *   ⎇ main +12 -3 │ ctx ▰▰▰▱▱▱▱▱▱▱ 31% 62k/200k │ cache 94% · R1.2M W48k
 *
 * Cache totals come from the transcript (stdin only has the current context),
 * so they exclude subagents. Narrow terminals drop cache first, then git.
 */

import { spawnSync } from "node:child_process";
import { readFileSync } from "node:fs";

const BAR_WIDTH = 10;

// ../pi/tokyonight-day.json
const fg = (hex) => {
	const n = parseInt(hex, 16);
	return (s) => `\x1b[38;2;${n >> 16};${(n >> 8) & 255};${n & 255}m${s}\x1b[39m`;
};
const success = fg("587539");
const error = fg("f52a65");
const warning = fg("b15c00");
const muted = fg("6172b0");
const dim = fg("848cb5");
const label = (s) => dim(`${s} `);
const level = (bad, warn) => (bad ? error : warn ? warning : success);

const SEP = dim(" │ ");

const strip = (s) => s.replace(/\x1b\[[0-9;]*m/g, "");
const segmenter = new Intl.Segmenter();
const charWidth = (g) => (/\p{Extended_Pictographic}|[ᄀ-ᅟ⺀-꓏가-힣豈-﫿︰-﹯＀-｠]/u.test(g) ? 2 : 1);
const visibleWidth = (s) => [...segmenter.segment(strip(s))].reduce((w, g) => w + charWidth(g.segment), 0);

function truncate(s, width) {
	if (visibleWidth(s) <= width) return s;
	if (width < 1) return "";
	let out = "";
	let w = 0;
	for (const part of s.split(/(\x1b\[[0-9;]*m)/)) {
		if (part.startsWith("\x1b")) {
			out += part;
			continue;
		}
		for (const { segment } of segmenter.segment(part)) {
			w += charWidth(segment);
			if (w > width - 1) return `${out}\x1b[39m${dim("…")}`;
			out += segment;
		}
	}
	return out;
}

function fmtTokens(n) {
	if (n < 1000) return `${n}`;
	if (n < 1_000_000) return `${(n / 1000).toFixed(n < 10_000 ? 1 : 0)}k`;
	return `${(n / 1_000_000).toFixed(1)}M`;
}

function git(cwd, ...args) {
	const r = spawnSync("git", ["--no-optional-locks", "-C", cwd, ...args], { encoding: "utf8", timeout: 2000 });
	return r.status === 0 ? r.stdout.trim() : undefined;
}

function gitInfo(cwd) {
	const branch = git(cwd, "symbolic-ref", "--short", "-q", "HEAD") || git(cwd, "rev-parse", "--short", "HEAD");
	if (!branch) return git(cwd, "rev-parse", "--git-dir") ? success("⎇ detached") : warning("∉ no-git");
	let add = 0;
	let del = 0;
	for (const line of (git(cwd, "diff", "--cached", "--numstat", "--no-color") ?? "").split("\n")) {
		// Binary files report "-" for both counts; skip them.
		const m = line.match(/^(\d+)\s+(\d+)\s+/);
		if (m) {
			add += Number(m[1]);
			del += Number(m[2]);
		}
	}
	return success(`⎇ ${branch}`) + (add + del > 0 ? ` ${success(`+${add}`)} ${error(`-${del}`)}` : "");
}

// A response spans several transcript lines repeating its usage: keep the last
// one per message id.
function cacheTotals(path) {
	const total = { cacheRead: 0, cacheWrite: 0 };
	const byId = new Map();
	try {
		for (const line of readFileSync(path, "utf8").split("\n")) {
			if (!line.includes('"usage"')) continue;
			try {
				const { type, message } = JSON.parse(line);
				if (type === "assistant" && message?.usage) byId.set(message.id, message.usage);
			} catch {
				/* line being written: ignore */
			}
		}
	} catch {
		/* no transcript yet */
	}
	for (const u of byId.values()) {
		total.cacheRead += u.cache_read_input_tokens ?? 0;
		total.cacheWrite += u.cache_creation_input_tokens ?? 0;
	}
	return total;
}

const data = JSON.parse(readFileSync(0, "utf8"));
const width = Math.max(20, (Number(process.env.COLUMNS) || 80) - 4);
const cwd = data.workspace?.current_dir ?? data.cwd ?? process.cwd();

// Segments, dropped by priority (highest first) on narrow terminals.
const segs = [{ prio: 1, text: gitInfo(cwd) }];
const ctx = data.context_window ?? {};
const size = ctx.context_window_size ?? 0;
const pct = ctx.used_percentage;
if (pct != null && size > 0) {
	const p = Math.min(100, Math.max(0, pct));
	const filled = Math.round((p / 100) * BAR_WIDTH);
	const st = level(p > 85, p > 65);
	segs.push({
		prio: 0,
		text:
			label("ctx") + st("▰".repeat(filled)) + dim("▱".repeat(BAR_WIDTH - filled)) +
			` ${st(`${p.toFixed(0)}%`)} ${muted(`${fmtTokens(ctx.total_input_tokens ?? 0)}/${fmtTokens(size)}`)}`,
	});
} else if (size > 0) {
	segs.push({ prio: 0, text: `${label("ctx")}${dim("▱".repeat(BAR_WIDTH))} ${muted(`?/${fmtTokens(size)}`)}` });
}

const total = cacheTotals(data.transcript_path);
if (total.cacheRead || total.cacheWrite) {
	const u = ctx.current_usage;
	const prompt = u ? (u.input_tokens ?? 0) + (u.cache_read_input_tokens ?? 0) + (u.cache_creation_input_tokens ?? 0) : 0;
	const hit = prompt > 0 ? ((u.cache_read_input_tokens ?? 0) / prompt) * 100 : undefined;
	segs.push({
		prio: 2,
		text:
			label("cache") +
			(hit === undefined ? "" : level(hit < 50, hit < 80)(`${hit.toFixed(0)}%`) + dim(" · ")) +
			muted(`R${fmtTokens(total.cacheRead)} W${fmtTokens(total.cacheWrite)}`),
	});
}

const join = (xs) => xs.map((s) => s.text).join(SEP);
let shown = segs;
while (shown.length > 1 && visibleWidth(join(shown)) > width) {
	const worst = shown.reduce((a, b) => (b.prio > a.prio ? b : a));
	shown = shown.filter((s) => s !== worst);
}

console.log(`\x1b[0m${truncate(join(shown), width)}`);

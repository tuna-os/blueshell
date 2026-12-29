//! Agent awareness (RFC #22): the pure, GTK-free half of the herdr-style
//! agent integration. This module owns the state machine and the pattern
//! tables; the GTK glue (a periodic tick per surface that inspects the
//! pty's foreground process and samples the viewport) lives in
//! `surface_agent.zig` and feeds `next()` with observations.
//!
//! States, following herdr's classification:
//!
//!   - `none`    — no agent involved (or state cleared after `done` was seen)
//!   - `idle`    — agent in the foreground, output quiescent, no prompt-like
//!                 text: it's sitting at its input box waiting for a task
//!   - `working` — agent in the foreground and output is flowing
//!   - `blocked` — output quiescent AND the viewport tail looks like a
//!                 question (y/n, "Do you want…", approval prompts)
//!   - `done`    — a detected agent left the foreground; sticky until the
//!                 user looks at the tab (the GTK side clears it on focus)
//!
//! Detection and classification are heuristics by design (this is the
//! herdr approach): they only run for processes the user listed in
//! `agent-detect`, which defaults to empty (feature off).

const std = @import("std");

pub const State = enum {
    none,
    idle,
    working,
    blocked,
    done,
    /// A program reported an error (OSC 7501 only; never guessed).
    failed,

    /// The more urgent of two states, for combining split panes.
    pub fn urgent(a: State, b: State) State {
        return if (b.urgency() > a.urgency()) b else a;
    }

    fn urgency(self: State) u8 {
        return switch (self) {
            .none => 0,
            .idle => 1,
            .working => 2,
            .done => 3,
            .failed => 4,
            .blocked => 5,
        };
    }
};

/// One observation tick's worth of inputs to the state machine.
pub const Input = struct {
    /// A configured agent process is in the foreground of the pty.
    agent_present: bool,

    /// An agent was present at some point since the last reset. Owned by
    /// the caller (cleared when `done` is acknowledged / state resets).
    agent_seen: bool,

    /// The viewport changed since the previous tick.
    screen_changed: bool,

    /// Consecutive ticks without a viewport change.
    quiet_ticks: u32,

    /// The tail of the viewport text (last few hundred bytes is enough);
    /// scanned case-insensitively for blocked patterns.
    tail: []const u8,
};

/// Number of quiet ticks before we classify quiescence (idle/blocked)
/// instead of keeping the previous state. At the surface's 2s tick this
/// is ~4 seconds of no output.
pub const quiet_threshold: u32 = 2;

/// Prompt-like patterns that mark a quiescent agent as `blocked`, matched
/// case-insensitively against the viewport tail. Sourced from the dialogs
/// of common agent CLIs (Claude Code, Codex, aider, …); herdr uses the
/// same approach. Hardcoded for now — a config override is an RFC open
/// question and can layer on later.
pub const blocked_patterns = [_][]const u8{
    "do you want",
    "would you like",
    "waiting for",
    "y/n",
    "yes/no",
    "approv", // approve / approval
    "permission",
    "confirm",
    "press enter",
    "proceed?",
    "allow this",
};

test "agent_monitor: the most urgent pane wins" {
    const testing = std.testing;
    try testing.expectEqual(State.blocked, State.urgent(.blocked, .working));
    try testing.expectEqual(State.blocked, State.urgent(.working, .blocked));
    try testing.expectEqual(State.done, State.urgent(.working, .done));
    try testing.expectEqual(State.idle, State.urgent(.none, .idle));
}

/// Advance the state machine by one tick.
pub fn next(prev: State, in: Input) State {
    if (!in.agent_present) {
        // The agent left the foreground: if we ever saw one, the run is
        // done and stays done until the caller resets (on focus).
        return if (in.agent_seen) .done else .none;
    }

    // Agent in the foreground.
    if (in.screen_changed) return .working;
    if (in.quiet_ticks >= quiet_threshold) {
        if (containsBlockedPattern(in.tail)) return .blocked;
        return .idle;
    }

    // Not enough quiet to reclassify; a fresh detection starts as working.
    return switch (prev) {
        .none, .done => .working,
        else => prev,
    };
}

/// Whether `tail` contains any blocked pattern, ASCII-case-insensitively.
pub fn containsBlockedPattern(tail: []const u8) bool {
    for (blocked_patterns) |pat| {
        if (indexOfIgnoreCase(tail, pat) != null) return true;
    }
    return false;
}

fn indexOfIgnoreCase(haystack: []const u8, needle: []const u8) ?usize {
    if (needle.len == 0 or haystack.len < needle.len) return null;
    var i: usize = 0;
    while (i <= haystack.len - needle.len) : (i += 1) {
        var j: usize = 0;
        while (j < needle.len) : (j += 1) {
            if (std.ascii.toLower(haystack[i + j]) != std.ascii.toLower(needle[j])) break;
        } else return i;
    }
    return null;
}

const ws = " \t\r\n";

/// Last non-empty '/'-separated component of `path` (empty if none).
fn lastComponent(path: []const u8) []const u8 {
    var it = std.mem.splitBackwardsScalar(u8, path, '/');
    while (it.next()) |comp| if (comp.len > 0) return comp;
    return "";
}

/// Whether `comp` equals `name`, or starts with `name` followed by a
/// non-alphanumeric character (`claude-code`, `claude_code`, `claude.js`
/// match `claude`; `claudette` does not). ASCII case-insensitive.
fn componentMatches(comp: []const u8, name: []const u8) bool {
    if (comp.len < name.len) return false;
    if (!std.ascii.eqlIgnoreCase(comp[0..name.len], name)) return false;
    return comp.len == name.len or !std.ascii.isAlphanumeric(comp[name.len]);
}

/// Whether any component of the path-like `token` matches `name`.
fn pathHasAgent(token: []const u8, name: []const u8) bool {
    var comps = std.mem.splitScalar(u8, token, '/');
    while (comps.next()) |comp| {
        if (comp.len > 0 and componentMatches(comp, name)) return true;
    }
    return false;
}

fn isPython(base: []const u8) bool {
    return std.mem.startsWith(u8, base, "python");
}

/// Interpreters whose script argument can identify an agent, so
/// `node /usr/lib/claude-code/cli.js` is detected.
fn isInterpreter(base: []const u8) bool {
    if (isPython(base)) return true;
    const names = [_][]const u8{ "node", "nodejs", "bun", "deno", "ruby", "perl", "sh", "bash" };
    for (names) |n| if (std.mem.eql(u8, base, n)) return true;
    return false;
}

/// Whether `name` occurs in `haystack` with a non-alphanumeric character
/// (or the string edge) on both sides. ASCII case-insensitive.
fn containsBounded(haystack: []const u8, name: []const u8) bool {
    var from: usize = 0;
    while (indexOfIgnoreCase(haystack[from..], name)) |rel| {
        const start = from + rel;
        const end = start + name.len;
        const before_ok = start == 0 or !std.ascii.isAlphanumeric(haystack[start - 1]);
        const after_ok = end == haystack.len or !std.ascii.isAlphanumeric(haystack[end]);
        if (before_ok and after_ok) return true;
        from = start + 1;
    }
    return false;
}

fn cmdlineHasAgent(cmdline: []const u8, name: []const u8) bool {
    // A name with a '/' or whitespace can't equal one path component,
    // so look for it in the whole command line.
    if (std.mem.indexOfAny(u8, name, "/ \t\r\n") != null) {
        return containsBounded(cmdline, name);
    }

    var tokens = std.mem.tokenizeAny(u8, cmdline, ws);
    const prog = tokens.next() orelse return false;
    const base = lastComponent(prog);
    if (componentMatches(base, name)) return true;

    // Only an interpreter's script (or python -m module) counts; other
    // arguments are data (`grep claude file`, `vim ~/claude-notes/todo.md`).
    if (!isInterpreter(base)) return false;
    const python = isPython(base);
    const runner = std.mem.eql(u8, base, "bun") or std.mem.eql(u8, base, "deno");
    var skipped_subcommand = false;
    while (tokens.next()) |tok| {
        if (python and std.mem.eql(u8, tok, "-m")) {
            const module = tokens.next() orelse return false;
            return componentMatches(module, name);
        }
        if (tok[0] == '-') continue;
        if (runner and !skipped_subcommand and
            (std.mem.eql(u8, tok, "run") or std.mem.eql(u8, tok, "x")))
        {
            skipped_subcommand = true;
            continue;
        }
        return pathHasAgent(tok, name);
    }
    return false;
}

/// Match the pty's foreground process against the configured agent list.
/// `comm` is the process group leader's comm (no trailing newline);
/// `cmdline` is its full command line with NULs already replaced by
/// spaces. A name matches if it equals comm (ASCII case-insensitive), or
/// by one of these rules on the cmdline, also case-insensitive:
///
/// - Program: the last path component of argv[0] equals the name or
///   starts with it followed by a non-alphanumeric character
///   (`claude-code`, `claude_code`; not `claudette`). Directory components
///   of argv[0] don't count.
/// - Script: when argv[0] is an interpreter (node, bun, deno, python*,
///   ruby, perl, sh, bash), the first argument not starting with '-' is the
///   script, and any of its path components matches by the same rule. For
///   bun and deno a leading `run` or `x` is skipped. For python*, the
///   token after `-m` is the module and is checked instead.
/// - Names containing '/' or whitespace (`gh copilot`) are searched in the
///   whole cmdline, bounded by non-alphanumeric characters or its edges.
///
/// So `claude` matches `claude`, `/usr/local/bin/claude-code --resume`,
/// `node /usr/lib/claude-code/cli.js` and `bun run /opt/claude-code/cli.js`,
/// but not `vim codex-notes.md` (for `codex`), `pip install requests` (for
/// `pi`), `git commit -m fix-claude-docs`, `grep claude file`,
/// `./claude-notes/run.sh` or `bun run build`.
pub fn matchAgent(
    names: []const [:0]const u8,
    comm: []const u8,
    cmdline: []const u8,
) ?[]const u8 {
    for (names) |name| {
        if (name.len == 0) continue;
        if (std.ascii.eqlIgnoreCase(comm, name)) return name;
        if (cmdlineHasAgent(cmdline, name)) return name;
    }
    return null;
}

test "agent_monitor: none until an agent shows up" {
    const testing = std.testing;
    try testing.expectEqual(State.none, next(.none, .{
        .agent_present = false,
        .agent_seen = false,
        .screen_changed = true,
        .quiet_ticks = 0,
        .tail = "just a shell prompt $",
    }));
}

test "agent_monitor: output flowing means working" {
    const testing = std.testing;
    try testing.expectEqual(State.working, next(.none, .{
        .agent_present = true,
        .agent_seen = true,
        .screen_changed = true,
        .quiet_ticks = 0,
        .tail = "",
    }));
    // Stays working while quiet is below the threshold.
    try testing.expectEqual(State.working, next(.working, .{
        .agent_present = true,
        .agent_seen = true,
        .screen_changed = false,
        .quiet_ticks = 1,
        .tail = "",
    }));
}

test "agent_monitor: quiescent with a question is blocked" {
    const testing = std.testing;
    try testing.expectEqual(State.blocked, next(.working, .{
        .agent_present = true,
        .agent_seen = true,
        .screen_changed = false,
        .quiet_ticks = quiet_threshold,
        .tail = "Do you want to make this edit? \xe2\x9d\xaf 1. Yes",
    }));
    // Case-insensitive.
    try testing.expectEqual(State.blocked, next(.working, .{
        .agent_present = true,
        .agent_seen = true,
        .screen_changed = false,
        .quiet_ticks = quiet_threshold,
        .tail = "PROCEED? [Y/N]",
    }));
}

test "agent_monitor: quiescent without a question is idle" {
    const testing = std.testing;
    try testing.expectEqual(State.idle, next(.working, .{
        .agent_present = true,
        .agent_seen = true,
        .screen_changed = false,
        .quiet_ticks = quiet_threshold,
        .tail = "ready for your next task",
    }));
}

test "agent_monitor: agent exit is done and sticky" {
    const testing = std.testing;
    try testing.expectEqual(State.done, next(.working, .{
        .agent_present = false,
        .agent_seen = true,
        .screen_changed = false,
        .quiet_ticks = 0,
        .tail = "",
    }));
    // Still done on later ticks until the caller resets agent_seen.
    try testing.expectEqual(State.done, next(.done, .{
        .agent_present = false,
        .agent_seen = true,
        .screen_changed = false,
        .quiet_ticks = 5,
        .tail = "",
    }));
    // A new agent run leaves done immediately.
    try testing.expectEqual(State.working, next(.done, .{
        .agent_present = true,
        .agent_seen = true,
        .screen_changed = false,
        .quiet_ticks = 0,
        .tail = "",
    }));
}

test "agent_monitor: matchAgent comm and cmdline" {
    const testing = std.testing;
    const names = [_][:0]const u8{ "claude", "codex" };

    try testing.expectEqualStrings("claude", matchAgent(
        &names,
        "claude",
        "claude",
    ).?);
    try testing.expectEqualStrings("claude", matchAgent(
        &names,
        "node",
        "node /usr/lib/claude-code/cli.js chat",
    ).?);
    try testing.expectEqualStrings("codex", matchAgent(
        &names,
        "CODEX",
        "",
    ).?);
    try testing.expectEqualStrings("claude", matchAgent(
        &names,
        "node",
        "node /usr/bin/claude",
    ).?);
    try testing.expect(matchAgent(&names, "bash", "bash -l") == null);
    try testing.expect(matchAgent(&.{}, "claude", "claude") == null);
}

test "agent_monitor: matchAgent rejects substring-only cmdline hits" {
    const testing = std.testing;
    try testing.expect(matchAgent(&.{"codex"}, "vim", "vim codex-notes.md") == null);
    try testing.expect(matchAgent(&.{"pi"}, "pip", "pip install requests") == null);
    try testing.expect(matchAgent(&.{"claude"}, "git", "git commit -m fix-claude-docs") == null);
    try testing.expectEqualStrings("claude", matchAgent(
        &.{"claude"},
        "node",
        "node /usr/lib/claude-code/cli.js chat",
    ).?);
}

test "agent_monitor: matchAgent limits cmdline matches to program and script" {
    const testing = std.testing;
    const claude = [_][:0]const u8{"claude"};
    const codex = [_][:0]const u8{"codex"};

    // Data arguments never match, even as a whole word or directory part.
    try testing.expect(matchAgent(&claude, "grep", "grep claude file") == null);
    try testing.expect(matchAgent(&claude, "man", "man claude") == null);
    try testing.expect(matchAgent(&claude, "vim", "vim /home/u/claude-notes/todo.md") == null);
    try testing.expect(matchAgent(&codex, "less", "less ~/codex-docs/README") == null);
    try testing.expect(matchAgent(&claude, "node", "node app.js /opt/claude/x") == null);

    // Directory component must end at a non-alphanumeric boundary.
    try testing.expect(matchAgent(&claude, "node", "node /opt/claudette/cli.js") == null);
    try testing.expect(matchAgent(&claude, "node", "node /opt/claude_code/cli.js") != null);
    try testing.expect(matchAgent(&claude, "node", "node /opt/claude/cli.js") != null);

    // Case-insensitive, interpreter flags skipped, trailing slash.
    try testing.expect(matchAgent(&claude, "node", "node /opt/Claude-Code/cli.js") != null);
    try testing.expect(matchAgent(&claude, "node", "node --no-warnings /usr/bin/claude") != null);
    try testing.expect(matchAgent(&claude, "python3", "python3 -u /opt/claude-code/main.py") != null);
    try testing.expect(matchAgent(&claude, "node", "node /usr/lib/claude/") != null);
    try testing.expect(matchAgent(&claude, "bash", "/usr/bin/CLAUDE --resume") != null);
    try testing.expect(matchAgent(&claude, "node", "node") == null);
    try testing.expect(matchAgent(&claude, "x", "") == null);
}

test "agent_monitor: matchAgent names with a slash or whitespace" {
    const testing = std.testing;

    try testing.expectEqualStrings("gh copilot", matchAgent(
        &.{"gh copilot"},
        "gh",
        "gh copilot suggest",
    ).?);
    try testing.expectEqualStrings("claude-code/cli.js", matchAgent(
        &.{"claude-code/cli.js"},
        "node",
        "node /usr/lib/claude-code/cli.js chat",
    ).?);
    try testing.expect(matchAgent(&.{"gh copilot"}, "gh", "gh copilots") == null);
    try testing.expect(matchAgent(&.{"gh copilot"}, "gh", "xgh copilot") == null);
    // A later whole-word hit is found after an earlier unbounded one.
    try testing.expect(matchAgent(&.{"gh copilot"}, "gh", "xgh copilot; gh copilot") != null);
}

test "agent_monitor: matchAgent component rules for program and script" {
    const testing = std.testing;
    const claude = [_][:0]const u8{"claude"};
    const codex = [_][:0]const u8{"codex"};
    const pi = [_][:0]const u8{"pi"};

    try testing.expect(matchAgent(&claude, "x", "/usr/local/bin/claude-code --resume") != null);
    try testing.expect(matchAgent(&claude, "node", "node /usr/lib/claude-code") != null);
    try testing.expect(matchAgent(&claude, "bun", "bun run /opt/claude-code/cli.js") != null);
    try testing.expect(matchAgent(&codex, "deno", "deno run -A /opt/codex/cli.ts") != null);
    try testing.expect(matchAgent(&claude, "python3", "python3 -m claude_agent") != null);

    // Directory components of argv[0] don't count.
    try testing.expect(matchAgent(&pi, "foo", "/home/u/pi-hole/bin/foo") == null);
    try testing.expect(matchAgent(&claude, "run.sh", "./claude-notes/run.sh") == null);
    // The `run` subcommand is skipped, not taken as the script.
    try testing.expect(matchAgent(&claude, "bun", "bun run build") == null);
}

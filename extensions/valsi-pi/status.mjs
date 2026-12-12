// SPDX-License-Identifier: GPL-3.0-or-later

// Eat's OSC 51 message protocol encodes each argument separately.
// Only emit fixed lifecycle labels in Valsi's own interactive terminal.
export function registerTerminalStatus(pi, env = process.env, output = process.stdout) {
	if (env.VALSI_EAT_STATUS !== "1" || !output.isTTY) return;

	const encode = (text) => Buffer.from(text).toString("base64");
	const report = (state) => {
		output.write(`\x1b]51;e;M;${encode("valsi-status")};${encode(state)}\x1b\\`);
	};

	pi.on("session_start", () => report("idle"));
	pi.on("agent_start", () => report("working"));
	// agent_end may still be followed by automatic retries or queued work.
	pi.on("agent_settled", (_event, ctx) => {
		if (ctx.isIdle()) report("done");
	});

	// Only the Pi dialog sees the text. The status channel never receives
	// a question, an answer, a tool call ID or a terminal transcript.
	return async function ask(question, signal, ctx) {
		if (!ctx.hasUI || ctx.mode !== "tui" || signal?.aborted) {
			throw new Error("No interactive Valsi question dialog available");
		}
		const title = question.replace(/[\x00-\x1f\x7f-\x9f]/g, " ").trim();
		if (!title) throw new Error("Provide a question");
		report("blocked");
		try {
			const reply = await ctx.ui.input("Agent: " + title, "Reply (Esc cancels)", { signal });
			if (signal?.aborted || !reply?.trim()) {
				throw new Error("No reply. The user did not make a decision.");
			}
			return reply;
		} finally {
			report("working");
		}
	};
}

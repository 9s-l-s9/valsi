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
}

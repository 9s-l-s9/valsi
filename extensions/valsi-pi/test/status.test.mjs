// SPDX-License-Identifier: GPL-3.0-or-later
import assert from "node:assert/strict";
import test from "node:test";
import { registerTerminalStatus } from "../status.mjs";

function setup(env = { VALSI_EAT_STATUS: "1" }, isTTY = true) {
	const events = {};
	const output = [];
	const ask = registerTerminalStatus(
		{ on: (name, callback) => { events[name] = callback; } },
		env,
		{ isTTY, write: (text) => output.push(text) },
	);
	return { events, output, ask };
}

test("no terminal messages outside interactive Valsi sessions", () => {
	assert.deepEqual(setup({}).events, {});
	assert.deepEqual(setup({ VALSI_EAT_STATUS: "0" }).events, {});
	assert.deepEqual(setup(undefined, false).events, {});
	assert.equal(setup({}).ask, undefined);
	assert.equal(setup(undefined, false).ask, undefined);
});

test("Pi owns the question, only blocked and working reach the terminal status handler", async () => {
	const { ask, output } = setup();
	const signal = new AbortController().signal;
	const ctx = { mode: "tui", hasUI: true, ui: {
		input: async (title, _placeholder, options) => {
			assert.equal(title, "Agent: Private question?");
			assert.equal(options.signal, signal);
			assert.deepEqual(output, ["\x1b]51;e;M;dmFsc2ktc3RhdHVz;YmxvY2tlZA==\x1b\\"]);
			return "Private reply";
		},
	} };
	assert.equal(await ask("Private\nquestion?", signal, ctx), "Private reply");
	assert.equal(output[1], "\x1b]51;e;M;dmFsc2ktc3RhdHVz;d29ya2luZw==\x1b\\");
	assert.equal(output.length, 2);
});

test("cancellation, empty answers and unavailable dialogs never supply a decision", async () => {
	const { ask, output } = setup();
	const ctx = { mode: "tui", hasUI: true, ui: {} };
	await assert.rejects(ask("Q", undefined, { ...ctx, mode: "rpc" }));
	await assert.rejects(ask("Q", AbortSignal.abort(), ctx));
	await assert.rejects(ask("   ", undefined, ctx));
	assert.equal(output.length, 0);
	for (const value of [undefined, "  "]) {
		ctx.ui.input = async () => value;
		await assert.rejects(ask("Q", undefined, ctx), /No reply/);
		assert.ok(output.at(-1).includes("d29ya2luZw=="));
	}
	ctx.ui.input = async () => { throw new Error("closed"); };
	await assert.rejects(ask("Q", undefined, ctx), /closed/);
	assert.ok(output.at(-1).includes("d29ya2luZw=="));
});

test("only fixed Eat labels are sent, after retries and follow-ups settle", () => {
	const { events, output } = setup();
	events.session_start({ reason: "startup" });
	events.agent_start({ prompt: "private" });
	assert.equal(events.agent_end, undefined);
	events.agent_settled({}, { isIdle: () => false });
	assert.equal(output.length, 2);
	events.agent_settled({ messages: ["private"] }, { isIdle: () => true });
	assert.deepEqual(output, [
		"\x1b]51;e;M;dmFsc2ktc3RhdHVz;aWRsZQ==\x1b\\",
		"\x1b]51;e;M;dmFsc2ktc3RhdHVz;d29ya2luZw==\x1b\\",
		"\x1b]51;e;M;dmFsc2ktc3RhdHVz;ZG9uZQ==\x1b\\",
	]);
});

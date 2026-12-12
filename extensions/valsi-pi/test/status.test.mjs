// SPDX-License-Identifier: GPL-3.0-or-later
import assert from "node:assert/strict";
import test from "node:test";
import { registerTerminalStatus } from "../status.mjs";

function setup(env = { VALSI_EAT_STATUS: "1" }, isTTY = true) {
	const events = {};
	const output = [];
	registerTerminalStatus(
		{ on: (name, callback) => { events[name] = callback; } },
		env,
		{ isTTY, write: (text) => output.push(text) },
	);
	return { events, output };
}

test("no terminal messages outside interactive Valsi sessions", () => {
	assert.deepEqual(setup({}).events, {});
	assert.deepEqual(setup({ VALSI_EAT_STATUS: "0" }).events, {});
	assert.deepEqual(setup(undefined, false).events, {});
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

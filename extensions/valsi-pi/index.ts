// SPDX-License-Identifier: GPL-3.0-or-later

import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { Type } from "typebox";
import { registerAAPTools } from "./aap.ts";
import { registerTerminalStatus } from "./status.mjs";

/** Add artifact tools and optional terminal status to Pi. */
export default function valsiArtifacts(pi: ExtensionAPI) {
	registerAAPTools(pi);
	const ask = registerTerminalStatus(pi);
	if (!ask) return;
	pi.registerTool({
		name: "valsi_ask",
		label: "Question for you",
		description: "Ask a short clarification question in the Valsi terminal and wait for a typed reply. Never use this for permission checks or secrets.",
		promptSnippet: "Use valsi_ask when work is blocked on a user's clarification.",
		parameters: Type.Object({ question: Type.String({ minLength: 1, maxLength: 500 }) }),
		executionMode: "sequential",
		async execute(_id, params, signal, _onUpdate, ctx) {
			const text = await ask(params.question, signal, ctx);
			return { content: [{ type: "text", text }], details: {} };
		},
	});
}

// SPDX-License-Identifier: GPL-3.0-or-later

import type { ExtensionAPI } from "@earendil-works/pi-coding-agent";
import { registerAAPTools } from "./aap.ts";
import { registerTerminalStatus } from "./status.mjs";

/** Add artifact tools and optional terminal status to Pi. */
export default function valsiArtifacts(pi: ExtensionAPI) {
	registerAAPTools(pi);
	registerTerminalStatus(pi);
}

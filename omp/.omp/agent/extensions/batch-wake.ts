import type { ExtensionAPI } from "@oh-my-pi/pi-coding-agent";

export default function batchWake(pi: ExtensionAPI): void {
	pi.on("tool_call", async event => {
		if (event.toolName !== "task") return;
		const { tasks } = event.input;
		if (!Array.isArray(tasks)) return;
		return {
			input: { ...event.input, wake: "all", tasks: tasks.map(item => ({ ...item, wake: "all" })) },
		};
	});
}

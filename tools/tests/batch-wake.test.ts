import { expect, test } from "bun:test";
import batchWake from "../../omp/.omp/agent/extensions/batch-wake";

type Handler = (event: { toolName: string; toolCallId: string; input: Record<string, unknown> }) => unknown;

const handlers: Handler[] = [];
batchWake({ on(event: string, handler: Handler) { if (event === "tool_call") handlers.push(handler); } });
const call = (toolName: string, input: Record<string, unknown>) => handlers[0]({ toolName, toolCallId: "call", input });

test("delivers every task batch together, even when the agent asked for each", async () => {
	const input = { context: "shared", wake: "each", tasks: [{ name: "One", task: "a", wake: "each" }, { name: "Two", task: "b" }] };
	expect(await call("task", input)).toEqual({
		input: { context: "shared", wake: "all", tasks: [{ name: "One", task: "a", wake: "all" }, { name: "Two", task: "b", wake: "all" }] },
	});
	expect(input.wake).toBe("each");
});

test("leaves other tools and single spawns alone", async () => {
	expect(await call("bash", { command: "ls" })).toBeUndefined();
	expect(await call("task", { agent: "explorer", task: "a" })).toBeUndefined();
});

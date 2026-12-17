import { test } from "node:test";
import assert from "node:assert/strict";
import { countPlaceholders, shouldExpand } from "../mods/claude-reader/lib.js";

test("Reader counts collapsed pastes and expands only on a new one", () => {
  assert.equal(countPlaceholders(["❯ [Pasted text #1 +30 lines]"]), 1);
  assert.equal(countPlaceholders(["❯ hi"]), 0);
  assert.equal(countPlaceholders(null), null);
  assert.equal(shouldExpand(0, 1), true);
  assert.equal(shouldExpand(1, 1), false);
  assert.equal(shouldExpand(null, 1), false);
});

import { test } from "node:test";
import assert from "node:assert/strict";
import { SCALE, scaled, sizer } from "../mods/groups/scale.js";

test("scaled grows by the factor and rounds to half pixels", () => {
  assert.equal(SCALE, 1.12);
  assert.equal(scaled(16), 18);
  assert.equal(scaled(13), 14.5);
  assert.equal(scaled(30), 33.5);
  assert.equal(scaled(1.5), 1.5);
  assert.equal(scaled(0), 0);
  assert.equal(scaled(10, 1), 10);
});

test("sizer leaves the rail unscaled", () => {
  assert.equal(sizer(true)(16), 16);
  assert.equal(sizer(false)(16), 18);
});

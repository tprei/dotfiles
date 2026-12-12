import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { formatBinding, parseBinding, type Behavior } from "../src/codec";

const { behaviors }: { behaviors: Behavior[] } = JSON.parse(
  readFileSync(join(import.meta.dir, "fixtures", "device.json"), "utf8"),
);

test("modifier wrappers and shifted names map to HID usages and back", () => {
  const chord = parseBinding("&kp LC(LS(V))", behaviors);
  const tilde = parseBinding("&kp TILDE", behaviors);

  expect(chord.param1).toBe(0x03070019);
  expect(formatBinding(chord, behaviors)).toBe("&kp LC(LS(V))");
  expect(tilde.param1).toBe(0x02070035);
  expect(formatBinding(tilde, behaviors)).toBe("&kp TILDE");
});

test("the highest modifier bit stays an unsigned 32-bit value", () => {
  const rightGui = parseBinding("&kp RG(A)", behaviors);

  expect(rightGui.param1).toBe(0x80070004);
  expect(formatBinding(rightGui, behaviors)).toBe("&kp RG(A)");
});

test("layer and profile numbers above 255 are rejected", () => {
  expect(() => parseBinding("&mo 4294967297", behaviors)).toThrow("4294967297");
  expect(() => parseBinding("&bt BT_SEL 256", behaviors)).toThrow("256");
});

test.each([
  "&lt 1 SPACE",
  "&mt LSHFT A",
  "&bt BT_SEL 2",
  "&bt BT_CLR",
  "&rgb_ug RGB_TOG",
  "&ext_power EP_TOG",
  "&kp C_VOL_UP",
  "&kp RA(E)",
])("%s survives parsing and formatting", (token) => {
  expect(formatBinding(parseBinding(token, behaviors), behaviors)).toBe(token);
});

test("a usage without a name is kept as a hex literal", () => {
  const keyPress = parseBinding("&kp A", behaviors).behaviorId;

  expect(formatBinding({ behaviorId: keyPress, param1: 0x00070099, param2: 0 }, behaviors)).toBe("&kp 0x00070099");
  expect(parseBinding("&kp 0x00070099", behaviors).param1).toBe(0x00070099);
});

test("unknown names are rejected with the offending text", () => {
  expect(() => parseBinding("&kp NOPE", behaviors)).toThrow("NOPE");
  expect(() => parseBinding("&bogus", behaviors)).toThrow("&bogus");
});

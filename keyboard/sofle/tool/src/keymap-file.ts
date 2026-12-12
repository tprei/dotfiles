import { formatBinding, parseBinding, type Behavior, type Layer } from "./codec";

export const SOFLE_ROWS = [12, 12, 12, 14, 10] as const;
const KEY_COUNT = 60;

const HEADER = `/*
 * Sofle keymap as stored on the keyboard, read over the ZMK Studio RPC.
 * After editing keys in ZMK Studio run \`just sofle-dump\`. After editing this file run \`just sofle-apply\`.
 * Encoders, the lower+raise adjust layer, and hardware settings are compiled into the firmware: see vendor/sofle.keymap.
 */

#include <behaviors.dtsi>
#include <dt-bindings/zmk/keys.h>
#include <dt-bindings/zmk/bt.h>
#include <dt-bindings/zmk/rgb.h>
#include <dt-bindings/zmk/ext_power.h>
#include <dt-bindings/zmk/outputs.h>

/ {
    keymap {
        compatible = "zmk,keymap";
`;

function formatRows(tokens: readonly string[]): string[] {
  const width = Math.max(...tokens.map((token) => token.length)) + 2;
  const gap = " ".repeat(width * 2);
  const lines: string[] = [];
  let offset = 0;
  for (const [row, size] of SOFLE_ROWS.entries()) {
    const cells = tokens.slice(offset, offset + size).map((token) => token.padEnd(width));
    offset += size;
    const left = cells.slice(0, size / 2).join("");
    const right = cells.slice(size / 2).join("");
    let line = left + right;
    if (row < 3) {
      line = left + gap + right;
    } else if (row === 4) {
      line = gap + left + right;
    }
    lines.push(`                ${line}`.trimEnd());
  }
  return lines;
}

export function formatKeymap(layers: readonly Layer[], behaviors: readonly Behavior[]): string {
  const nodes = layers.map((layer) => {
    if (layer.bindings.length !== KEY_COUNT) {
      throw new Error(`layer "${layer.name}" has ${layer.bindings.length} bindings, expected ${KEY_COUNT}`);
    }
    if (!/^[\w .-]+$/.test(layer.name)) {
      throw new Error(`layer name "${layer.name}" cannot be written to a keymap file; rename it in ZMK Studio`);
    }
    const node = `${layer.name.toLowerCase().replace(/[^a-z0-9_]/g, "_")}_layer`;
    const rows = formatRows(layer.bindings.map((binding) => formatBinding(binding, behaviors)));
    return [
      "",
      `        ${node} {`,
      `            display-name = "${layer.name}";`,
      "            bindings = <",
      ...rows,
      "            >;",
      "        };",
    ].join("\n");
  });
  return `${HEADER}${nodes.join("\n")}\n    };\n};\n`;
}

function closingBrace(text: string, open: number): number {
  let depth = 0;
  for (let index = open; index < text.length; index++) {
    if (text[index] === "{") {
      depth++;
    } else if (text[index] === "}") {
      depth--;
      if (depth === 0) {
        return index;
      }
    }
  }
  throw new Error("unbalanced braces in keymap file");
}

function keymapBody(text: string): string {
  const marker = text.indexOf('compatible = "zmk,keymap"');
  if (marker < 0) {
    throw new Error('no node with compatible = "zmk,keymap" in keymap file');
  }
  let depth = 0;
  for (let index = marker; index >= 0; index--) {
    if (text[index] === "}") {
      depth++;
    } else if (text[index] === "{") {
      if (depth === 0) {
        return text.slice(index + 1, closingBrace(text, index));
      }
      depth--;
    }
  }
  throw new Error("unbalanced braces in keymap file");
}

function childNodes(body: string): { name: string; body: string }[] {
  const nodes: { name: string; body: string }[] = [];
  let index = 0;
  while (index < body.length) {
    const open = body.indexOf("{", index);
    if (open < 0) {
      break;
    }
    const close = closingBrace(body, open);
    const name = /([A-Za-z0-9_]+)\s*$/.exec(body.slice(index, open))?.[1];
    if (name === undefined) {
      throw new Error("layer node without a name in keymap file");
    }
    nodes.push({ name, body: body.slice(open + 1, close) });
    index = close + 1;
  }
  return nodes;
}

export function parseKeymap(source: string, behaviors: readonly Behavior[]): Layer[] {
  const text = source.replace(/\/\*[\s\S]*?\*\//g, "").replace(/\/\/.*$/gm, "");
  const defines = new Map(
    [...text.matchAll(/^[ \t]*#define[ \t]+(\w+)[ \t]+(\d+)[ \t]*$/gm)].map((match) => [match[1], match[2]]),
  );
  const layers: Layer[] = [];
  for (const node of childNodes(keymapBody(text))) {
    const bindings = /(?<![\w-])bindings\s*=\s*<([^>]*)>\s*;/.exec(node.body)?.[1];
    if (bindings === undefined) {
      continue;
    }
    const name = /display-name\s*=\s*"([^"]*)"/.exec(node.body)?.[1] ?? node.name.replace(/_layer$/, "");
    const tokens: string[][] = [];
    for (const word of bindings.split(/\s+/).filter((part) => part !== "")) {
      if (word.startsWith("&")) {
        tokens.push([word]);
      } else {
        const current = tokens.at(-1);
        if (current === undefined) {
          throw new Error(`layer "${name}": "${word}" appears before any binding`);
        }
        current.push(defines.get(word) ?? word);
      }
    }
    if (tokens.length !== KEY_COUNT) {
      throw new Error(`layer "${name}" has ${tokens.length} bindings, expected ${KEY_COUNT}`);
    }
    layers.push({
      id: layers.length,
      name,
      bindings: tokens.map((token) => parseBinding(token.join(" "), behaviors)),
    });
  }
  return layers;
}

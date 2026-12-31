// Writes Sources/O2Code/Resources/lucide.json: the shapes a T3 project icon can be named after.
// Use the version T3 ships, so the same names exist: node dev/lucide.mjs <lucide-static folder> <lucide-react folder>
// Both are the unpacked npm packages of one version (0.564.0 for now).
import { readFileSync, writeFileSync } from "node:fs";
const [shapes, react] = process.argv.slice(2);
const nodes = JSON.parse(readFileSync(`${shapes}/icon-nodes.json`, "utf8"));
const icons = {};
for (const [name, parts] of Object.entries(nodes)) {
  icons[name] = parts.map(([tag, at]) => `<${tag} ${Object.entries(at).map(([k, v]) => `${k}="${v}"`).join(" ")}/>`).join("");
}
// Older names T3 still accepts, such as code-2 for code-xml.
const aliases = {};
for (const [, alias, name] of readFileSync(`${react}/dist/esm/dynamicIconImports.js`, "utf8").matchAll(/"([a-z0-9-]+)": \(\) => import\('\.\/icons\/([a-z0-9-]+)\.js'\)/g)) {
  if (alias !== name && !icons[alias] && icons[name]) aliases[alias] = name;
}
const version = JSON.parse(readFileSync(`${shapes}/package.json`, "utf8")).version;
writeFileSync("Sources/O2Code/Resources/lucide.json", JSON.stringify({ version, icons, aliases }));
console.log(`${Object.keys(icons).length} icons, ${Object.keys(aliases).length} older names`);

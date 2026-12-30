// Rebuild after editing examples/home/orbit.js. Use terser 5.39.0 on NODE_PATH.
const fs = require('node:fs');
const path = require('node:path');
const {minify} = require('terser');
const base = path.resolve(__dirname, '../examples/home/orbit');
async function main() {
  const source = fs.readFileSync(base + '.js', 'utf8');
  const html = fs.readFileSync(base + '.html', 'utf8');
  const {code} = await minify(source, {compress:{passes:2}, mangle:true, format:{max_line_len:160}});
  if (!code || !html.includes('<script>')) throw Error('Missing Orbit script');
  const result = html.replace(/<script>[\s\S]*?<\/script>/, () => '<script>\n' + code + '\n</script>');
  if (Buffer.byteLength(result) >= 65536) throw Error('Template exceeds 64 KiB');
  if (process.argv.includes('--check')) {
    if (result !== html) throw Error('Rebuild orbit.html using scripts/build_orbit.cjs');
  } else fs.writeFileSync(base + '.html', result);
}
main().catch(error => { console.error(error); process.exitCode = 1; });

// Builds ./dist from index.html, injecting Supabase settings from environment variables.
const fs = require('fs');
const url = process.env.SUPABASE_URL, key = process.env.SUPABASE_PUBLISHABLE_KEY;
if (!url || !key) { console.error('Set SUPABASE_URL and SUPABASE_PUBLISHABLE_KEY'); process.exit(1); }
if (/service_role|sb_secret_/.test(key)) { console.error('Refusing to use a secret key in frontend'); process.exit(1); }
fs.rmSync('dist', { recursive: true, force: true }); fs.mkdirSync('dist');
fs.copyFileSync('index.html', 'dist/index.html');
fs.writeFileSync('dist/config.js', `window.CFG=${JSON.stringify({ url, anon: key })};`);
console.log('dist ready');

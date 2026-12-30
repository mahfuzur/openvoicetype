#!/usr/bin/env node
// Checks the built documentation site (scripts/preview-site.sh runs it): every link and image between pages resolves,
// every #section exists, the links the site sends to GitHub (assets/site.js) point at files that exist in the repository,
// no page loads anything from another host, and the favicon and logos are small files.
//
// Usage: node scripts/check-site.mjs <built site> <repository root>

import fs from "node:fs";
import path from "node:path";

const [site, repoRoot] = process.argv.slice(2);
if (!site || !repoRoot) {
  console.error("usage: check-site.mjs <built site> <repository root>");
  process.exit(2);
}
const problems = [];
const pages = [];
// The favicon, and an <img> drawn at up to this many CSS pixels, may weigh this much.
const smallImagePx = 96;
const smallImageBytes = 50000;

// Every page in the site's layout, which says its base URL and its source file (Archify's diagram pages are generated,
// and checked by render-diagrams.sh).
const attr = (html, name) => (html.match(new RegExp(`<html[^>]*\\s${name}="([^"]*)"`)) || [])[1];
const isSitePage = (file) => attr(fs.readFileSync(file, "utf8"), "data-source") !== undefined;
(function walk(dir) {
  for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
    const full = path.join(dir, entry.name);
    if (entry.isDirectory()) walk(full);
    else if (entry.name.endsWith(".html") && isSitePage(full)) pages.push(full);
  }
})(site);
if (!pages.length) {
  console.error("check-site: no pages with the site's layout");
  process.exit(1);
}
const base = attr(fs.readFileSync(pages[0], "utf8"), "data-baseurl").replace(/\/$/, "");

const idsCache = new Map();
function idsOf(file) {
  if (!idsCache.has(file)) {
    const html = fs.readFileSync(file, "utf8");
    idsCache.set(file, new Set([...html.matchAll(/\sid="([^"]+)"/g)].map((m) => m[1])));
  }
  return idsCache.get(file);
}

// The built file for a site path, or null.
function builtFile(pathname) {
  if (!pathname.startsWith(base + "/")) return null;
  const rel = decodeURIComponent(pathname.slice(base.length)) || "/";
  let file = path.join(site, rel);
  if (rel.endsWith("/")) file = path.join(file, "index.html");
  if (fs.existsSync(file) && fs.statSync(file).isDirectory()) file = path.join(file, "index.html");
  return fs.existsSync(file) ? file : null;
}

// The same rule as assets/site.js: a relative link, resolved against the page's source file in the repository, that
// leaves docs/ or points at a Markdown file opens on GitHub. Returns that repository path, or null.
function githubPath(href, source) {
  if (/^(?:[a-z][a-z0-9+.-]*:|#|\/)/i.test(href)) return null;
  const full = "docs/" + source;
  const out = [];
  for (const part of (full.slice(0, full.lastIndexOf("/") + 1) + href.split("#")[0].split("?")[0]).split("/")) {
    if (part === "..") out.pop();
    else if (part !== ".") out.push(part);
  }
  const repoPath = out.join("/");
  return !repoPath.startsWith("docs/") || /\.md$/i.test(repoPath) ? repoPath : null;
}

let links = 0;
let github = 0;
for (const page of pages) {
  const html = fs.readFileSync(page, "utf8");
  const source = attr(html, "data-source");
  const pageUrl = new URL("http://site" + base + "/" + path.relative(site, page).replace(/\\/g, "/"));
  const label = path.relative(site, page);

  // Anything loaded from another host.
  for (const m of html.matchAll(/<(script|img|iframe|source|link|video|audio)\b[^>]*?\s(src|srcset|href)="([^"]+)"/gi)) {
    const [, tag, name, value] = m;
    if (tag.toLowerCase() === "link" && !/rel="(stylesheet|icon|preload|modulepreload)"/i.test(m[0])) continue;
    if (/^(https?:)?\/\//i.test(value)) problems.push(`${label}: <${tag} ${name}> loads from another host: ${value}`);
  }
  if (/@import|url\(\s*["']?https?:/i.test(html)) problems.push(`${label}: CSS loads from another host`);

  // A small picture must be a small file: the favicon and the logos are on every page and load before anything is
  // scrolled to (the 512 px app icon was 170 KB behind a 28 px logo; docs/images/app-icon-216.png is for these).
  const heavy = new Set(); // reported once per page, however many tags use the file
  for (const m of html.matchAll(/<(img|link)\b[^>]*>/gi)) {
    const small = m[1].toLowerCase() === "link"
      ? /\srel="icon"/i.test(m[0])
      : Number((m[0].match(/\swidth="(\d+)"/i) || [])[1] || Infinity) <= smallImagePx;
    const value = (m[0].match(/\s(?:href|src)="([^"]+)"/i) || [])[1];
    if (!small || !value || heavy.has(value) || /^(?:[a-z][a-z0-9+.-]*:|\/\/)/i.test(value)) continue;
    const file = builtFile(new URL(value.replace(/&amp;/g, "&"), pageUrl).pathname); // a missing file is reported below
    const bytes = file ? fs.statSync(file).size : 0;
    if (bytes > smallImageBytes) {
      heavy.add(value);
      problems.push(`${label}: ${value} is ${bytes} bytes; a favicon or a picture drawn at ${smallImagePx} px or less ` +
        `may be ${smallImageBytes} (use images/app-icon-216.png for the logo)`);
    }
  }

  for (const m of html.matchAll(/<([a-z]+)\b[^>]*?\s(href|src)="([^"]*)"/gi)) {
    const [, tag, , raw] = m;
    const value = raw.replace(/&amp;/g, "&");
    if (!value || /^(?:[a-z][a-z0-9+.-]*:|\/\/)/i.test(value)) continue; // absolute URLs are the reader's to follow
    links++;
    const repoPath = tag.toLowerCase() === "a" ? githubPath(value, source) : null;
    if (repoPath !== null) {
      github++;
      if (!fs.existsSync(path.join(repoRoot, decodeURIComponent(repoPath)))) {
        problems.push(`${label}: ${value} → GitHub, but ${repoPath} isn't in the repository`);
      }
      continue;
    }
    const url = new URL(value, pageUrl);
    const file = builtFile(url.pathname);
    if (!file) {
      problems.push(`${label}: broken link ${value}`);
      continue;
    }
    if (url.hash && file.endsWith(".html") && isSitePage(file)) {
      const id = decodeURIComponent(url.hash.slice(1));
      if (id && !idsOf(file).has(id)) problems.push(`${label}: ${value}: no #${id} on that page`);
    }
  }
}

if (problems.length) {
  console.error(`check-site: ${problems.length} problem(s) in ${pages.length} pages:`);
  for (const p of [...new Set(problems)]) console.error("  " + p);
  process.exit(1);
}
console.log(`check-site: ${pages.length} pages, ${links} links and images checked (${github} open on GitHub), no third-party loads`);

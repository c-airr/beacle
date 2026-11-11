# Beacle website

Source of the site published at <https://c-airr.github.io/beacle/> (the
`gh-pages` branch of this repo).

- `index.html`, `favicon.ico`, `demo-poster.png` — the landing page. It is plain
  HTML with inline CSS and a little JS; no build step.
- `demo/` — the live demo, a Flutter web build of the panel against fake data.
  Generated output: do not edit by hand.
- `demo-src/` — the Flutter project the demo is built from. Demo-only: fake
  backend, demo data, no real API calls.

## Rebuilding the demo

```bash
cd site/demo-src
flutter build web --release --base-href ./
# output lands in site/demo-src/build/web
```

Then copy the build over `site/demo/`:

```powershell
Remove-Item -Recurse -Force ..\demo\*
Copy-Item -Recurse -Force .\build\web\* ..\demo\
```

`demo-src/pubspec.yaml` carries the panel version the demo was built from; bump
it when the demo is refreshed.

## Publishing

The site is served from the `gh-pages` branch, not from `main`. Copy the files
you changed (`index.html`, `demo/`, ...) onto that branch and push:

```powershell
git stash push -- site   # keep main clean while switching
git checkout gh-pages
# copy the changed files from the working tree, commit, push
git checkout main
git stash pop
```

GitHub Pages picks the push up within a minute.

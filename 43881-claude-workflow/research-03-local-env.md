# Research 03 — Local run + test environment

Date: 2026-08-18.

## Current state (VERIFIED) — NOT runnable as-is
- Ruby: only system `ruby 2.6.10` on PATH. Gemfile requires `>= 3.2.0, < 3.5.0`. → incompatible.
- No Ruby version manager installed (rbenv/rvm/asdf/mise/chruby all absent). No Ruby 3.x anywhere (checked
  common brew/rbenv paths). No brew ruby/rbenv formulae installed.
- No `Gemfile.lock`, no installed gems, no `vendor/bundle`/`.bundle`. Bundler on PATH is 1.17.2 (tied to ruby 2.6).
- No `config/database.yml` (only `.example`; its default adapter is mysql2).

## Available tooling on host
- Homebrew 6.0.11, Docker 29.6.1 + Compose 5.3.1.
- sqlite3 3.51.0 CLI present. Gemfile supports `sqlite3 ~> 2.5.0` → easiest zero-config DB for dev/test.

## What we actually need
- For phases 0–2 (settings, model, auth) the TEST SUITE is what matters, not the running web server.
- Minimum viable: Ruby 3.3.x (or 3.4, must be < 3.5) + `bundle install` (sqlite) + a test DB + `bin/rails test`.
- Running the web app (to click admin/My-account UI) is only needed for later UI phases (3–5); can defer.

## Two setup paths
### Option A — Native (rbenv + sqlite) [recommended for dev-speed]
1. `brew install rbenv ruby-build` (installs a version manager; non-interactive).
2. `rbenv install 3.3.x` (compiles Ruby — several minutes, non-interactive). Pin via `rbenv local` (writes
   `.ruby-version` — a repo file; add to .gitignore to avoid committing, OR use a shell env instead).
3. Create `config/database.yml` from sqlite stanza (development + test → db/*.sqlite3). NOT committed (git-ignored
   by Redmine's default .gitignore? VERIFY — likely yes).
4. `bundle install` (bundler shipped with Ruby 3.3; installs ~gems incl. sqlite3).
5. `bin/rails db:create db:migrate` (+ test: `RAILS_ENV=test bin/rails db:migrate` or `db:test:prepare`).
6. Run tests: `bin/rails test test/unit/<file>` (single) or `bundle exec rake test` (all). Admin login for UI:
   default seeded admin/admin after `bin/rails redmine:load_default_data` / db:seed.
- Pros: fast iterative `rails test`, standard Redmine dev workflow, sqlite already present.
- Cons: installs Ruby on host; compiling Ruby takes time.

### Option B — Docker (ruby:3.3 container + sqlite) [max isolation]
- Run a `ruby:3.3` container with the repo mounted; `bundle install` + tests inside; sqlite in-container.
- Pros: zero host changes beyond Docker (already installed); fully isolated/reversible (matches priorities).
- Cons: slower feedback loop; volume-mount + gem-cache friction; extra Dockerfile/compose to maintain.

## RESOLVED — WORKING SETUP (Option A native, sqlite) 2026-08-18
Installed: rbenv 1.3.2 + ruby-build (brew), Ruby 3.3.12 (rbenv, NOT set global — invoked via env), gems via
bundle (bundler 2.5.22), sqlite dev/test DB. `config/database.yml` created (sqlite, gitignored).
Smoke test PASSED: token_test.rb → 14 runs, 28 assertions, 0 failures.

### Canonical commands (shell state does NOT persist between tool calls → prefix every command)
```
cd /Users/kapitansen/redmine_feat_taxdome/redmine
export RBENV_VERSION=3.3.12 PATH="$HOME/.rbenv/shims:$PATH"

# one-time (already done): bundle install; RAILS_ENV=test bundle exec rake db:create db:migrate
# run a single test file:
RAILS_ENV=test bundle exec rails test test/unit/token_test.rb
# run a whole dir / all:
RAILS_ENV=test bundle exec rails test test/unit
```
Notes:
- Ruby 3.3.12 deliberately NOT `rbenv global` — system ruby (2.6) stays default; we pin per-command via
  RBENV_VERSION + shims on PATH, so no `.ruby-version` is written into the repo.
- After adding OUR migration (Phase 1), re-run `RAILS_ENV=test bundle exec rake db:migrate` before tests.
- Running the web server (later UI phases): `bundle exec rails server` in development env + seed admin
  (`bundle exec rake redmine:load_default_data` / db:seed → default admin/admin). Not needed for phases 0-2.

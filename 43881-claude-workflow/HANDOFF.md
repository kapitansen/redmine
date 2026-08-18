# HANDOFF — PAT feature (#43881), post code-review

_Last updated: 2026-08-18. This file is the "start here" pointer. Ground truth for decisions is CLAUDE.md
(sections 2 scope, 3 locked decisions, 5 roadmap). This file records WHERE we are and WHAT is left._

## TL;DR
All planned phases (0-6) are **complete, tested, and code-reviewed**. Two Medium review findings were fixed and
a regression test added. **Nothing is in-flight.** The only open items are optional / explicitly out-of-scope.
Immediate open question is a user decision (commit vs. more testing vs. pick up a deferred item).

## Branch & git state
- Branch: `feature/43881-personal-access-tokens` (base tag `6.1.2` = commit `1b5585ca9`).
- **Committed** (2 commits, the reviewed diff `6.1.2..HEAD`):
  - `99cdae563` Add Personal Access Tokens with scopes and hybrid management (#43881)
  - `3da5996be` Add PAT tests: multi-transport scope enforcement, admin-scope non-escalation, throttle & shown-once
- **UNCOMMITTED in working tree** (the post-review fixes — NOT yet committed):
  - `config/application.rb` — filter_parameters += [:password, :key, :token]
  - `app/controllers/my/personal_access_tokens_controller.rb` — toggle -> update_column
  - `app/controllers/admin/personal_access_tokens_controller.rb` — toggle -> update_column
  - `test/functional/my/personal_access_tokens_controller_test.rb` — + test_toggle_should_disable_expired_token
- Gitignored (won't show in `git status`): `CLAUDE.md`, `43881-claude-workflow/`, `.claude/`.

## What the code review found & how it was resolved (both FIXED + verified by hand)
1. **[Security, Medium] Log leak via `?key=` transport.** `config/application.rb:68` filtered only `:password`,
   so the plaintext PAT (and legacy api key) sent as a query param was written to request logs. Fixed by adding
   `:key, :token` to `filter_parameters`. Redaction only — no request-handling change. Also hardens the
   pre-existing legacy-key exposure.
2. **[Correctness, Medium] `toggle` silently no-ops on invalid tokens.** Both `My::` and `Admin::`
   `PersonalAccessTokensController#toggle` used `@token.update(active:)`, which runs validations;
   `validate_expires_on` (model ~line 133) has no `on: :create` guard, so disabling an EXPIRED or over-cap token
   returned false with no error shown, while `revoke!` (uses `update_column`) worked. Both toggles now use
   `update_column(:active, ...)`, matching `revoke!`. `usable?` still independently re-checks
   active/revoked/expired, so behavior at auth time is unchanged.

Reviewer confirmed clean (no action needed): legacy path byte-unchanged; admin-scope gating sound (admin? =
super && oauth_scope.include?(:admin)); SHA256 storage acceptable (no secure_compare needed); all
sudo/require_admin/require_login/flag-404 guards present. Minor UX-only note (left as-is): non-admins can see the
`admin` scope checkbox in the self-service form — harmless due to the intersection gate.

## Verification done for the fixes
- 4 PAT suites GREEN: `test/unit/personal_access_token_test.rb`,
  `test/functional/my/personal_access_tokens_controller_test.rb`,
  `test/functional/admin/personal_access_tokens_controller_test.rb`,
  `test/integration/api_test/personal_access_tokens_test.rb`
  → **64 runs, 154 assertions, 0 failures, 0 errors**.
- RuboCop clean on the 4 changed files.
- NOT yet run since the fixes: the full functional suite (broad regression sweep) — optional.

## Remaining roadmap tasks (ordered; NOTHING here is blocking)
1. **Decision — commit the review fixes.** The 4 modified files above are unstaged. Suggested: one focused
   commit, e.g. "Address code-review: filter PAT from logs; toggle bypasses validation (#43881)". Follow repo
   commit-message conventions; keep the co-author trailer per session rules if committing on the user's behalf.
2. **(Optional) Full functional + full unit regression sweep** before opening the MR, to be safe beyond the 4
   PAT suites. Command in "How to run" below.
3. **(Deferred, out of current scope — CLAUDE.md §2/§5 item 15)** Expiry notifications 30/7/1 days: Mailer +
   cron rake modeled on `redmine:send_reminders` (Redmine has no built-in scheduler). Designed in
   `plan-01-implementation.md` §Deferred. Do NOT start without an explicit go-ahead — it is not in the locked
   scope.
4. **(Deferred, optional, code-only)** Rename in-memory `oauth_scope` -> `token_scope` (attr_writer in user.rb,
   no migration). Pure refactor, non-blocking; only if the team wants the naming cleaned up.

## How to run (shell state does NOT persist — prefix every call)
```
cd /Users/kapitansen/redmine_feat_taxdome/redmine
export RBENV_VERSION=3.3.12 PATH="$HOME/.rbenv/shims:$PATH"
# The 4 PAT suites:
RAILS_ENV=test bundle exec rails test \
  test/unit/personal_access_token_test.rb \
  test/functional/my/personal_access_tokens_controller_test.rb \
  test/functional/admin/personal_access_tokens_controller_test.rb \
  test/integration/api_test/personal_access_tokens_test.rb
# Full suites (regression sweep):
RAILS_ENV=test bundle exec rails test        # unit+functional+integration
# RuboCop:
bundle exec rubocop --force-exclusion <files>
```
Dev server for live checks: `RAILS_ENV=development bundle exec rails server -p 3001 -b 127.0.0.1`
(same RBENV_VERSION/PATH exports). Admin login: admin / adminpass1 (lang en). Dev DB is sqlite (gitignored).
Feature gate: Setting `rest_api_pat_enabled` (default 0/off) — enable in Admin → Settings → API.

## Key files (for orientation)
- Model: `app/models/personal_access_token.rb` (generate/authenticate/usable?/revoke!/touch_last_used!/scopes).
- Auth hook: `app/controllers/application_controller.rb#find_current_user` (prefix-routed `rm_pat_`, flag-gated).
- Self-service: `app/controllers/my/personal_access_tokens_controller.rb` + views under `app/views/my/...`.
- Admin: `app/controllers/admin/personal_access_tokens_controller.rb` + `app/views/admin/...`; menu in
  `lib/redmine/preparation.rb`.
- Migration: `db/migrate/20260817230042_create_personal_access_tokens.rb` (no FK — mirrors legacy `tokens`).
- Settings: `config/settings.yml` (rest_api_pat_enabled=0, pat_default_lifetime_days=30, pat_max_lifetime_days=90).

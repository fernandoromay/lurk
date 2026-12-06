# Changelog

All notable changes to this project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/).

## [0.2.0.0] — 2026-12-06

### Added

#### Routing
- Path parameters `:param` with helpers `pathParamMaybe` /  `pathParam`

#### Content
- `Lurk.Content`: in-memory markdown store with frontmatter, generic `ContentItem` decode, and `getContent` / `getContentSub` / `getContentAll` getters

#### Cloudflare
- `Lurk.Cloudflare.Turnstile` — server-side token verification (`turnstileVerify`) and form guard (`cfTurnstile`) for CAPTCHA-free bot protection

#### Obfuscate
- `Lurk.Obfuscate`: polymorphic bot-proof content rendering via `obfuscate :: Bool -> a -> a` (True = bot, False = human). Instances for `Text` and `Html`

#### Database
- Multi-backend database layer (SQLite, MySQL, and PostgreSQL) with `DatabaseProvider` typeclass abstraction
- `DbConfig` configuration with zero-arg smart constructors (`sqliteConfig`, `mysqlConfig`, `postgresConfig`)
- Compile-time `m` QuasiQuoter for raw SQL queries
- Schema migration system with DDL generation and idempotent table creation
- Structured database logging with `DBLog` type
- Friendly error types (`DbError`) with formatted messages

#### CLI
- `lurk run` / `lurk build` auto-detects backend and writes `cabal.project.local` with appropriate flags
- `lurk sitemap --content`: generates an XML sitemap for content markdown files

### Fixed
- Session cleanup thread no longer dies silently
- Removed persistSession from idle expiry refresh path
- Race condition in log file lock

---

## [0.1.0.0] — 2026-06-29

Initial release.

### Added

#### Core
- `[lurk|...|]` QuasiQuoter for compile-time HTML templates with `{{expr}}` interpolation
- Type-safe i18n routing with implicit params (`get homePath homeAction`)
- File-backed session management with expiry, atomic writes, and `destroySession`
- CSRF token generation, validation, and WAI middleware
- Flash messages (`flashSuccess`, `flashError`, `flashWarning`)
- Composable `FormGuard` pipeline with honeypot, min submit time, MX verification, and field length guards
- Self-contained SMTP client (STARTTLS/SMTPS, AUTH LOGIN)
- Structured JSON logging with per-file mutex
- `.env` file loading (`loadEnv`, `getEnv`, `requireEnv`)
- SEO data types (title, meta, OG, Twitter cards, hreflang)
- Compile-time fingerprinted asset paths (`mkAssetPath`)
- Cloudflare typed header access
- HTTP security headers middleware
- Default 404/500 error views with exception middleware
- Cloudflare header detection (country, city, ASN, bot score)

#### CLI
- `lurk run` / `lurk build` — start dev server or build native binary
- `lurk kill [port]` — stop dev server
- `lurk deploy` / `lurk deploy init` — deploy via SSH (systemd), Docker, or shell scripts
- `lurk new website` — scaffold a complete project
- `lurk add page` / `lurk add form` / `lurk add email` — interactive scaffolding
- `--help` flag on all commands

#### Templates
- Website scaffold with router, controller, locale, view, and default layout
- Public assets (CSS, JS, robots.txt, sitemap.xml, llms.txt)

#### Tests
- Test suite covering sessions, CSRF, flash messages, requests, QQ, logging, security headers, error handling, language detection, and SMTP

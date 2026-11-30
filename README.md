# Inventra

Inventra is a multi-business stock management app built with Vite, Supabase Auth, and Supabase Postgres. The database enforces workspace isolation and admin/employee permissions with Row Level Security. Sales, purchases, and stock adjustments update inventory and the movement ledger atomically.

## GitHub Pages

This repository is configured to build and publish the Vite app from `main` through GitHub Actions. The site URL is `https://markopolo200dollars.github.io/inventra-stock-manager/`.

The app login page is public; staff still need email/password accounts, and Supabase RLS protects business data. This is a public repository, so source code and the creator contact details shown in the app are visible to visitors. The Supabase publishable key is designed for public clients. Never put a secret/service-role key in browser code or commit one here.

## Run locally

1. Install Node.js 22.12 or newer.
2. Copy `.env.example` to `.env.local` (PowerShell: `Copy-Item .env.example .env.local`).
3. Run `npm install` and `npm run dev`.
4. Open the local URL Vite prints, usually `http://localhost:5173`.

## Features

- Email/password sign-in and business workspace creation.
- Products, suppliers, low-stock thresholds, and QR labels.
- Sales and purchases that update stock atomically and create movement records.
- Admin and employee roles, invitations, role changes, and member removal.
- Inventory and transaction summaries with CSV export.
- RLS-protected multi-business data access.

## Supabase setup still required

- Add `https://markopolo200dollars.github.io/inventra-stock-manager/` to Supabase Auth's allowed redirect URLs.
- Configure production SMTP before sending employee invitations or password recovery emails.
- Verify sign-up, email verification, password reset, and invitation flows with real test accounts before onboarding businesses.
- Configure retention, backups, and monitoring before onboarding paying customers.

SQL migrations are in `supabase/migrations/`. The `invite-employee` Edge Function is in `supabase/functions/invite-employee/` and uses current Supabase key names with legacy environment-name fallbacks.


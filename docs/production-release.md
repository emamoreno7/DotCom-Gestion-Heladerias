# Che Gelato! — release 1.0.0

Production must use the separate **production** Neon branch, not development. Never seed the production database with the development pilot.

1. Apply migrations 001–013 to the fresh production branch. Verify all public tables use RLS.
2. Use the restricted production role `chegelato_app` with `SET LOCAL ROLE chegelato_reader` permission and no direct access to sales. Obtain the pooled production connection URI from Neon; do not commit it.
3. In Vercel production variables configure `DATABASE_URL`, `NEON_AUTH_BASE_URL`, `NEON_AUTH_COOKIE_SECRET` (fresh random 32+ character secret), `APP_ORIGIN` (actual HTTPS production origin), `NEXT_PUBLIC_PILOT_SIGNUP=1` (account registration; memberships still controlled by owner), and `NEXT_PUBLIC_DIGITAL_QR=0`.
4. Add the exact production HTTPS origin to Neon Auth trusted origins. Require verified email, revoke sessions on reset, disallow localhost. Use a dedicated email provider for commercial usage; shared SMTP is development-only recommended by Neon.
5. Only after variables are verified, merge `feat/pos-app` to `main` and verify the production deployment, manifest and PNG icons.
6. The owner registers and verifies their own email in the production app. In a privileged database transaction on the **production** branch, set `cg.owner_email` to that exact verified address, then run `db/seeds/production_bootstrap.sql`. No password is handled by the database bootstrap. It creates only the organization, local, owner and register; catalog and opening inventory are entered through the UI.
7. Verify login, password recovery, install on an actual device, real catalog/stock setup, ticket PDF, physical audit, financial CSV, cash reconciliation. No physical printer acceptance until hardware is available. No offline sales, no fiscal invoice and no automatic payment gateway.

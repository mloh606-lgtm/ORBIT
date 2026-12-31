# Administrator password recovery — manual private message

Settings → Access & personas → Password recovery → select a registered user → Copy Password Reset Message. No email is sent. Use Copy Message again if the clipboard was blocked, or select the message manually. Clear the message when finished.

Group Super Admins may select verified active group accounts; subsidiary administrators may select only eligible active accounts in their own workspace, excluding protected and privileged accounts. Generation requires AAL2 and uses the existing workspace authorization and audit. Limit: one request per recipient per two minutes and ten per actor per hour. The link is a sensitive, single-use bearer credential: only share privately with the actual account owner. The recipient must use their existing authenticator if one is enrolled. Do not open the link on an administrator's behalf or paste it into public channels or logs.

## Deployment and UAT
- Apply migration `20261231135000_orbit_admin_password_recovery.sql`, then deploy `orbit-admin-password-recovery` with JWT verification and the existing managed Supabase environment. Deploy frontend assets after approval. No custom SMTP required.
- The Edge Function uses service-role credentials only within the server and returns a native recovery-token link in the URL fragment. The recovery page requires an explicit Continue click, uses in-memory session storage, validates the account, and preserves MFA factors. No password, raw access token or recovery token is stored in ORBIT audit.
- Run `node --test tests/admin-password-recovery.cjs` (11 mocked endpoint/syntax tests).
- Before live use, verify the SQL permissions, audit entry, rate limit, group and subsidiary recipient lists and native recovery token against an approved QA user. Use that QA user to verify the actual password change, subsequent MFA sign-in and invalidated recovery link; never open a real colleague's recovery link.
- Rollback: restore the prior frontend release, remove/disable the Edge Function and revoke the new RPC grants. No existing data or account settings are changed by the migration. Previously issued recovery credentials remain governed by native Supabase expiration and consumption.

# ORBIT — Enterprise work and execution platform

**Current internal candidate:** ORBIT Horizon R6.7. Commercial release remains gated by production acceptance.

- Application: https://orbit.mloh606.workers.dev/
- Repository: https://github.com/mloh606-lgtm/ORBIT (`main`)
- Backend: Supabase (existing ORBIT project)
- ORBIT Core: `index.html`; FOREWARD: `foreward.html`; Horizon: `horizon.html`; Administration: `admin.html`.

## Production readiness

- [Seven-pass audit](docs/production/READINESS-AUDIT.md)
- [Defect register](docs/production/DEFECT-REGISTER.md)
- [Acceptance matrix](docs/production/UAT-MATRIX.md)
- [Release procedure](docs/production/RELEASE-PROCESS.md)
- [Calendar setup](GOOGLE_CALENDAR_SETUP.md)

## Verify and package locally

Node 22+; no dependency installation required.

```sh
node scripts/verify-release.cjs
node scripts/build-production.cjs
```

The second command creates `dist/` (must not already exist). It packages only approved runtime assets. Deploy **only its contents** after acceptance and owner approval; do not publish repository root. Existing Cloudflare deployment still needs to transition to this allowlist. Historical Netlify configuration and legacy pages remain for reference, not the production deployment method.

The current system is a controlled single-organisation workspace. External shared-customer tenancy is not certified. Only the public Supabase client URL/publishable key belong in frontend configuration; secrets must remain server-side. Never commit real credentials or business data.

# ORBIT production release procedure

The current candidate is Horizon R6.7. The shared product label remains Control Tower R5.9E.2 for FOREWARD compatibility; ORBIT has its own release label. `release-manifest.json` fingerprints runtime content and records the source baseline, not this documentation commit. Do not treat the manifest as independent proof of authenticated acceptance.

1. Freeze changes and confirm intended baseline on GitHub main.
2. Update the allowlist only after reviewing runtime dependencies. Do not add tests, source migrations, screenshots, documentation, or legacy demo routes to it. The legacy `foreward-full.html` and showcase are deliberately excluded; confirm no users need their direct URLs before switching deployment.
3. Update Git blob SHA-1 fingerprints for changed runtime files and record the actual tested source commit. The manifest cannot hash itself.
4. Run `node scripts/verify-release.cjs` with Node 22+ from the repository root. It fails on missing/mismatched fingerprints, required local runtime references, syntax errors or failed regression suites.
5. Run `node scripts/build-production.cjs` to create a new `dist/` directory (or pass a new output path). It executes the gate and copies only approved assets; never overwrites an existing directory. No dependencies or paid CI required.
6. Test the package on an isolated staging deployment with synthetic records. Complete the acceptance matrix, review the defect register, and obtain owner sign-off.
7. Publish the approved **dist contents only** to Cloudflare, not the repo root. Confirm current deployment path, redirect/auth configuration and any legacy route users before switching. Verify excluded paths return 404/403, version and fingerprints match, and sign-in/safe authenticated smoke checks pass. Edge Function changes use a separate deployment/rollback record.
8. Keep the previous deploy ID and approved artifact, database migration list, and recovery instructions. Revert static deployment using previous known-good artifact if needed; database changes need reviewed rollback/restoration plan.
9. Record release ID, baseline, deployment ID, tests, timestamp and known limitations. A successful deploy is not a commercial acceptance decision.

No automated hosted CI is enabled during this pass because the owner previously reported limited GitHub credits. The commands can be adopted in CI once the owner approves usage. Do not deploy the package or modify auth/production database as part of the read-only audit.

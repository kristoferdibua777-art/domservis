# Secret history scan: private triage and release gate

This check scans the full fetched history with the repository's scanner configuration.
It does not publish scanner output as an artifact or log.
A finding is a candidate, not proof a credential is valid or was used.

| Result | Required action |
| --- | --- |
| Scan passed | Record the exact revision and check URL. |
| Potential secrets detected | Keep the release blocked and notify the repository owner privately. |
| Scanner failed | Keep the release blocked; investigate the scanner or configuration before interpreting results. |

## Private triage

- Use an isolated, access-controlled checkout and the same pinned scanner and
  configuration as CI. Review only a fully redacted report on that computer.
  Do not upload reports or copy values, paths, commit locations, excerpts, or
  fingerprints into public issues, pull requests, or chat transcripts.
- For a confirmed credential, the authorized credential owner revokes or
  rotates it, checks the provider's audit trail, and verifies that dependent
  workloads still work. Removing a value from the current file is not a
  substitute for revocation.
- Do not rewrite history, change access or force-push as part of triage.
  If historical cleanup is needed, obtain separate approval and coordinate it
  with maintainers. Do not disable the gate or suppress real findings to pass CI.
- Keep unresolved findings and false-positive evidence in the authorized private
  process. Re-run the check at the exact release candidate after remediation.
  A green application test suite does not override a failed secret scan.

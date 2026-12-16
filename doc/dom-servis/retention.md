# Dispatch data retention review

On an approved non-production instance with synthetic data, run:

```sh
BEFORE=2026-01-01 bundle exec rake dom_servis:retention:inventory
```

`BEFORE` is mandatory and must be a past calendar date. The cutoff is exclusive at midnight UTC.
The task emits counts only. It does not change records, print identifiers or schedule deletions.
Only currently closed or cancelled jobs with the corresponding terminal timestamp before the
cutoff are counted; active, done-but-not-closed, and unstamped records are excluded.
Direct dispatch attachments and linked report items are counted separately; backing-ticket attachments are not counted.
Detached history has a separate count based on event creation time; it cannot be claimed as
part of the same case. Counts are operational estimates, not a transactional snapshot.

## Review before any retention action

- Establish a purpose-specific schedule and check legal holds and warranty/accounting needs.
  Being counted here does not make a record eligible for deletion.
- Reconcile dispatch reports/items and attachments, linked Zammad tickets/articles/attachments,
  customer records and relationships, and surviving dispatch history. A customer record or
  ticket may be used by other cases. Job deletion alone is not proof of erasure.
- Confirm the scope of existing history exports, backup retention and restore handling,
  downstream search indexes and third-party handoffs. This task does not inspect any of these.
- Validate proposed changes on synthetic records first; separately approve production actions.
  For any planned irreversible action, agree how authorized recovery works without
  accidentally restoring data that should remain erased.

No erasure workflow, backup purging, or automated schedule is enabled by this change.
Rollback simply removes the command; there is no schema change.

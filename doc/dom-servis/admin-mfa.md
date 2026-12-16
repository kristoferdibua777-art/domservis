# Staged administrator MFA and recovery

This read-only preflight does not change account records, sessions or global
settings. Continue to use the existing Zammad role-based MFA configuration.

1. In a non-production instance, identify every administrative role to be
   enforced, including custom roles and roles without `admin.security`.
   Confirm the authentication provider's MFA policy for SSO accounts separately.
2. Enroll two independently controlled security administrators with enabled
   factors, each with recovery codes secured offline. Never put codes in support
   tickets, logs or shared notes. Have each administrator verify factor sign-in
   and a recovery sign-in in a separate browser session. Replenish recovery
   codes and securely replace the stored set if necessary.
3. Run `bundle exec rake dom_servis:admin_mfa:readiness`. A nonzero exit
   means stop. This checks active users with `admin.security` and reports
   counts only. A successful run checks enrollment, not actual recovery or all
   administrative roles. Verify additional in-scope roles and users manually.
4. Record the existing enforced role selection. With separate approval, add only
   the pilot role first. For a role with administrative security permissions, run
   `bundle exec rake 'dom_servis:admin_mfa:enforce[ROLE_ID,verified-recovery]'`
   after recording the previous selection and manually verifying recovery.
   The task preserves any existing role selections and refuses to write unless
   every active role member and at least two security administrators are ready.
   For other roles, use the native two-factor settings after manual checks. Confirm regular
   sign-in, recovery and the unenrolled user's enrollment prompt via the actual
   login routes before adding further roles. Keep a tested, enrolled
   administrator session alive during the change; do not use this preflight
   as proof of enforcement for SSO or non-interactive credentials.
5. To roll back a pilot, restore the prior enforced-role selection from the
   retained administrator session. Do not disable native MFA or clear
   individual factors as part of configuration rollback. If all access is lost,
   use the documented privileged, separately authorized recovery process.

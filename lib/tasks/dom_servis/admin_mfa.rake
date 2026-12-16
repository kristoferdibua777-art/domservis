# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

namespace :dom_servis do
  namespace :admin_mfa do
    desc 'Check administrator MFA enrollment and recovery readiness without changing settings'
    task readiness: :environment do
      administrators = User.with_permissions('admin.security').to_a
      ready = administrators.count { |user| DomServis::AdminMfaReadiness.ready?(user) }

      puts "Security administrators with a configured factor and recovery codes: #{ready}/#{administrators.size}"
      abort 'Not ready: enroll every security administrator and verify two independent recovery paths.' if administrators.size < 2 || ready != administrators.size

      puts 'Enrollment preflight passed. Verify sign-in and recovery independently before enabling enforcement.'
    end
  end
end

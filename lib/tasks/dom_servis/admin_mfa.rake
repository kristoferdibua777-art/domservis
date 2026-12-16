# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

namespace :dom_servis do
  namespace :admin_mfa do
    desc 'Enable native MFA enrollment enforcement for one ready administrator role'
    task :enforce, %i[role_id confirmation] => :environment do |_task, args|
      unless args[:role_id].to_s.match?(/\A[1-9][0-9]*\z/) && args[:confirmation] == 'verified-recovery'
        abort 'Provide a role ID and verified-recovery after independently testing sign-in and recovery.'
      end

      abort 'Not ready: no enforcement settings changed.' if !DomServis::AdminMfaReadiness.enforce!(args[:role_id].to_i)

      puts 'Native MFA enrollment enforcement enabled for the selected role.'
    end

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

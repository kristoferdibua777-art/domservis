# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

namespace :dom_servis do
  namespace :retention do
    desc 'Count dispatch retention review candidates before an explicit UTC date. Always read-only.'
    task inventory: :environment do
      inventory = DomServis::Dispatch::RetentionInventory.new(before: ENV.fetch('BEFORE', nil))
      puts JSON.generate(inventory.execute)
    end
  end
end

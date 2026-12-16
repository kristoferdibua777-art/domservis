# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

require 'rails_helper'

RSpec.describe DomServis::Dispatch::RetentionInventory do
  let(:cutoff) { Time.utc(2026, 1, 1) }

  it 'requires an explicit past date in strict ISO format' do
    [nil, '', '20260101', '2026-02-31', Time.current.utc.to_date.iso8601].each do |value|
      expect { described_class.new(before: value) }.to raise_error(ArgumentError, /past UTC date/)
    end
  end

  it 'reports only counts for jobs and history in scope, without modifying records' do
    closed = job_with(status: 'closed', closed_at: cutoff - 1.second)
    job_with(status: 'cancelled', cancelled_at: cutoff - 1.second)
    job_with(status: 'closed', closed_at: cutoff)
    job_with(status: 'closed', closed_at: nil)
    active = job_with(status: 'pool', closed_at: cutoff - 1.second)
    linked_event = DomServis::DispatchEvent.create!(event_type: 'created', dispatch_job: closed)
    DomServis::DispatchEvent.create!(event_type: 'created', dispatch_job: active)
    DomServis::DispatchEvent.create!(event_type: 'deleted', created_at: cutoff - 1.second)
    DomServis::DispatchEvent.create!(event_type: 'deleted', created_at: cutoff)

    expect(described_class.new(before: '2026-01-01').execute).to eq(
      before_utc:                      '2026-01-01',
      closed_jobs:                     1,
      cancelled_jobs:                  1,
      linked_tickets:                  0,
      linked_dispatch_events:          1,
      detached_dispatch_events:        1,
      linked_dispatch_reports:         0,
      linked_dispatch_report_items:    0,
      linked_dispatch_attachments:     0,
    )
    expect(closed.reload.status).to eq('closed')
    expect(linked_event.reload.dispatch_job_id).to eq(closed.id)
  end

  def job_with(**attributes)
    job = DomServis::DispatchJob.create!(service_type: 'Synthetic installation', address: 'Synthetic address', status: 'pool')
    job.update_columns(**attributes)
    job
  end
end

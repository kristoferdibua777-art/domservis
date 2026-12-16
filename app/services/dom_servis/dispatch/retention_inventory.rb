# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

# Estimates what an approved retention operation would need to review.
# This is deliberately not an erasure operation or an eligibility decision.
class DomServis::Dispatch::RetentionInventory
  def initialize(before:)
    @before = Date.iso8601(before.to_s)
    unless before.to_s == @before.iso8601 && @before < Time.current.utc.to_date
      raise ArgumentError, 'BEFORE must be a past UTC date in YYYY-MM-DD format.'
    end
  rescue Date::Error
    raise ArgumentError, 'BEFORE must be a past UTC date in YYYY-MM-DD format.'
  end

  def execute
    cutoff = Time.utc(@before.year, @before.month, @before.day)
    jobs = DomServis::DispatchJob
    closed = jobs.where(status: 'closed', closed_at: ...cutoff)
    cancelled = jobs.where(status: 'cancelled', cancelled_at: ...cutoff)
    candidates = closed.or(cancelled)
    candidate_ids = candidates.select(:id)

    events = DomServis::DispatchEvent
    {
      before_utc:                      @before.iso8601,
      closed_jobs:                     closed.count,
      cancelled_jobs:                  cancelled.count,
      linked_tickets:                  candidates.distinct.count(:ticket_id),
      linked_dispatch_events:          events.where(dispatch_job_id: candidate_ids).count,
      detached_dispatch_events:        events.where(dispatch_job_id: nil, created_at: ...cutoff).count,
      linked_dispatch_reports:         DomServis::DispatchReport.where(dispatch_job_id: candidate_ids).count,
    }
  end
end

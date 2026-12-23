# Copyright (C) 2012-2026 Zammad Foundation, https://zammad-foundation.org/

class DomServis::Dispatch::JobsController < DomServis::Dispatch::BaseController
  # New jobs always start unassigned in the pool: the master is set through
  # take/assign and the lifecycle timestamps are maintained by the model.
  CREATE_FORBIDDEN_PARAMS = %i[assignee_id published_at taken_at completed_at closed_at cancelled_at].freeze

  # Business fields of a job. Every saved change of one of them ends up in the
  # job's event history with its old and new value. assignee_id is here for
  # the master a move back to the pool drops.
  AUDITED_FIELDS = %w[
    organization_id status assignee_id priority visit_day visit_date visit_time service_type
    client_name client_phone address description comment source work_tags
  ].freeze

  # Fields whose change has its own event type (see collect_tracked_changes).
  # Changes of the other audited fields are listed in one 'updated' event.
  FIELD_EVENT_TYPES = {
    'status'          => 'status_changed',
    'priority'        => 'priority_changed',
    'visit_day'       => 'moved_weekday',
    'comment'         => 'comment_added',
    'description'     => 'description_updated',
    'organization_id' => 'organization_changed',
    'work_tags'       => 'tags_changed',
  }.freeze

  # visit_date (YYYY-MM-DD) narrows the list to one day, e.g. for the
  # dispatcher calendar, which must not depend on the board's newest page.
  def index
    drop_full_response_for_masters!
    scope = dispatch_job_scope.ordered_recent
    scope = scope.where(visit_date: params[:visit_date].to_s) if params[:visit_date].present?

    model_index_render(scope, params)
  end

  def show
    drop_full_response_for_masters!
    model_show_render(dispatch_job_scope, params)
  end

  def create
    ensure_create_params_allowed!
    attributes = job_create_params
    ensure_dispatch_tags_exist!(attributes[:work_tags])

    job = DomServis::DispatchJob.new(attributes)
    authorize job, :create?
    ensure_action_allowed!('create_job')
    ensure_action_allowed!('publish_to_pool')

    partner = DomServis::Dispatch::BoardPartner.for(current_user)
    if partner
      job.assign_attributes(organization: partner.organization, request_source: partner.source, source: 'manual')
    end

    ActiveRecord::Base.transaction do
      job.created_by = current_user
      job.updated_by = current_user
      job.save!

      create_event!(job, 'created', source: job.source)
      create_event!(job, 'published')
      sync_backing_ticket!(job, strict: true, ensure_created: true)
    end

    model_item_render(job, status: :created)
  end

  def update
    job = dispatch_job_scope.find(params[:id])
    authorize job, :update?
    ensure_action_allowed!('edit_all_fields')
    ensure_fields_editable!(job_update_params.keys)
    ensure_dispatch_tags_exist!(job_update_params[:work_tags]) if job_update_params.key?(:work_tags)

    attributes = job_update_params
    partner = dispatch_board_partner
    tracked_changes = job.with_lock do
      if partner
        requested_organization = attributes.key?(:organization_id) ? normalized_assignee_id(attributes[:organization_id]) : job.organization_id
        raise Exceptions::Forbidden if job.organization_id != partner.organization.id || requested_organization != partner.organization.id
      end

      apply_update!(job, attributes)
    end
    sync_backing_ticket!(job, changes: tracked_changes)

    model_item_render(job)
  end

  def assign
    job = dispatch_job_scope.find(params[:id])
    authorize job, :update?
    ensure_action_allowed!('change_assignee')

    assignee_id = normalized_assignee_id(params.require(:assignee_id))
    raise Exceptions::UnprocessableEntity, __('Invalid assignee.') if assignee_id.blank?

    assignee = User.find_by(id: assignee_id)
    raise Exceptions::UnprocessableEntity, __('Invalid assignee.') if assignee.blank?
    raise Exceptions::UnprocessableEntity, __('Assignee must be an active user.') if assignee.active == false
    raise Exceptions::Forbidden, __('Assignee must be a Dom-Servis master.') if !assignee.permissions?('dom_servis.master')

    previous_assignee_id = nil

    job.with_lock do
      raise Exceptions::UnprocessableEntity, __('Cannot assign a finished dispatch job.') if !DomServis::DispatchWorkflow.assignable?(job.status)

      previous_assignee_id = job.assignee_id
      job.update!(
        assignee_id:   assignee.id,
        status:        job.status == 'pool' ? 'taken' : job.status,
        updated_by_id: current_user.id,
      )

      create_event!(job, 'assigned', { from: previous_assignee_id, to: assignee.id }.merge(saved_status_change(job)))
    end

    sync_backing_ticket!(job, changes: { 'assigned' => { from: previous_assignee_id, to: assignee.id } })

    model_item_render(job)
  end

  def destroy
    job = dispatch_job_scope.find(params[:id])
    authorize job, :destroy?
    ensure_action_allowed!('delete_job')

    # The history outlives the job: the last event says who deleted it and
    # what it was, and all events stay detached with the job code.
    job.transaction do
      create_event!(job, 'deleted', deleted_job_snapshot(job))
      job.destroy!
    end

    model_destroy_render_item
  end

  def take
    job = dispatch_job_scope.find(params[:id])
    authorize job, :take?
    ensure_action_allowed!('take_job')

    conflict = nil
    taken    = false

    job.with_lock do
      if job.assignee_id.present? && job.assignee_id != current_user.id
        conflict = job
        next
      end

      # Taking a job that is already yours is a no-op.
      next if job.assignee_id == current_user.id && job.status != 'pool'
      raise Exceptions::UnprocessableEntity, __('Only pool jobs can be taken.') if job.status != 'pool'

      job.update!(
        assignee_id:   current_user.id,
        status:        'taken',
        updated_by_id: current_user.id,
      )
      create_event!(job, 'taken')
      taken = true
    end

    if conflict
      render json: redact_client_contacts(conflict.attributes_with_association_ids, conflict), status: :conflict
      return
    end

    sync_backing_ticket!(job, changes: { 'taken' => { to: current_user.id } }) if taken

    model_item_render(job)
  end

  def release
    job = dispatch_job_scope.find(params[:id])
    authorize job, :release?
    ensure_action_allowed!('release_to_pool')

    job.with_lock do
      raise Exceptions::UnprocessableEntity, "A dispatch job in '#{job.status}' cannot be released to the pool." if !DomServis::DispatchWorkflow.releasable?(job.status)

      previous_assignee_id = job.assignee_id
      job.update!(DomServis::DispatchWorkflow.transition_attributes('pool').merge(updated_by_id: current_user.id))
      create_event!(job, 'released', { from: previous_assignee_id }.merge(saved_status_change(job)))
    end

    sync_backing_ticket!(job, changes: { 'released' => {} })

    model_item_render(job)
  end

  def update_status
    job = dispatch_job_scope.find(params[:id])
    authorize job, :update_status?

    status          = params.require(:status).to_s
    previous_status = nil
    changed         = false

    job.with_lock do
      previous_status = job.status
      updates         = status_transition_updates!(job, status)
      next if updates.blank?

      job.update!(updates.merge(updated_by_id: current_user.id))
      create_event!(job, 'status_changed', from: previous_status, to: status)
      create_untracked_changes_event!(job, %w[status_changed])
      changed = true
    end

    sync_backing_ticket!(job, changes: { 'status_changed' => { from: previous_status, to: status } }) if changed

    model_item_render(job)
  end

  def move_day
    job = dispatch_job_scope.find(params[:id])
    authorize job, :update?
    ensure_action_allowed!('move_job_day')
    ensure_field_editable!('visit_day')

    visit_day = params.require(:visit_day).to_s
    raise Exceptions::UnprocessableEntity, __('Invalid dispatch visit day.') if DomServis::DispatchJob::VISIT_DAYS.exclude?(visit_day)

    updates = {
      visit_day:,
      visit_date: params[:visit_date].presence || job.visit_date,
    }

    job.with_lock do
      job.update!(updates.merge(updated_by_id: current_user.id))
      create_event!(job, 'moved_weekday', from: job.visit_day_before_last_save, to: job.visit_day)
      create_untracked_changes_event!(job, %w[moved_weekday])
    end

    sync_backing_ticket!(job, changes: { 'moved_weekday' => { from: job.visit_day_before_last_save, to: job.visit_day } })

    model_item_render(job)
  end

  def change_priority
    job = dispatch_job_scope.find(params[:id])
    authorize job, :update?
    ensure_action_allowed!('change_priority')
    ensure_field_editable!('priority')

    priority = params.require(:priority).to_s
    raise Exceptions::UnprocessableEntity, __('Invalid dispatch job priority.') if DomServis::DispatchJob::PRIORITIES.exclude?(priority)

    job.with_lock do
      job.update!(priority:, updated_by_id: current_user.id)
      create_event!(job, 'priority_changed', from: job.priority_before_last_save, to: job.priority)
    end

    sync_backing_ticket!(job, changes: { 'priority_changed' => { from: job.priority_before_last_save, to: job.priority } })

    model_item_render(job)
  end

  # Reads a client message pasted into the new job form and returns a draft of
  # the form with checks (see DomServis::Intake::TextDraft). Nothing is saved:
  # the dispatcher creates the job after checking the draft.
  def parse_input
    input = params[:input].to_s.strip
    raise Exceptions::UnprocessableEntity, __('No input submitted.') if input.blank?
    raise Exceptions::UnprocessableEntity, "Текст слишком длинный: больше #{DomServis::Intake::TextDraft::MAX_LENGTH} символов." if input.length > DomServis::Intake::TextDraft::MAX_LENGTH

    ensure_action_allowed!('create_job')

    render json: DomServis::Intake::TextDraft.new(text: input).call, status: :ok
  end

  # Syncs the backing ticket again after a failure was recorded on the job.
  def resync_ticket
    job = dispatch_job_scope.find(params[:id])
    authorize job, :resync_ticket?

    sync_backing_ticket!(job)
    raise Exceptions::UnprocessableEntity, "Тикет не обновлён: #{job.ticket_sync_error}" if job.ticket_sync_failed_at.present?

    model_item_render(job)
  end

  # The master report of a job (see DomServis::DispatchReport) with what the
  # current user may see and do with it.
  def report
    job = dispatch_job_scope.find(params[:id])
    authorize job, :show?

    render json: report_response(job), status: :ok
  end

  # Saves the master report. With finish the job moves to done in the same
  # step, through in_progress when it was only taken.
  def save_report
    job = dispatch_job_scope.find(params[:id])
    authorize job, :save_report?
    ensure_report_editable!(job)

    finish = ActiveModel::Type::Boolean.new.cast(params[:finish]) || false
    status_changes = {}

    job.with_lock do
      require_complete = finish || %w[done closed].include?(job.status)
      report = DomServis::Dispatch::ReportSaver.new(job:, user: current_user, params: report_params).save!(require_complete:)
      create_event!(job, 'report_saved', total: report.total.to_f, items: report.live_items.size, complete: report.complete?)
      status_changes = finish_job!(job) if finish
    end

    job.reload
    changes = status_changes
    changes = changes.merge('report_saved' => { 'text' => job.report.ticket_note }) if job.report.complete?
    sync_backing_ticket!(job, changes:)

    render json: report_response(job), status: :ok
  end

  private

  def job_create_params
    permitted_job_params.except(*CREATE_FORBIDDEN_PARAMS).merge(
      status: 'pool',
      source: permitted_job_params[:source].presence || 'manual',
    )
  end

  def ensure_create_params_allowed!
    raise Exceptions::UnprocessableEntity, __('New dispatch jobs always start in the pool.') if params[:status].present? && params[:status].to_s != 'pool'

    forbidden = CREATE_FORBIDDEN_PARAMS.select { |key| params[key].present? }
    return if forbidden.blank?

    raise Exceptions::UnprocessableEntity, "Dispatch job create does not accept #{forbidden.join(', ')}. Assign a master through the assign action."
  end

  # Single entry point for status changes requested through /status and the
  # generic update: checks the transition against DispatchWorkflow and the
  # role policy, and returns the attributes to write ({} when nothing changes).
  def status_transition_updates!(job, status)
    status = status.to_s
    raise Exceptions::UnprocessableEntity, __('Invalid dispatch job status.') if !DomServis::DispatchWorkflow.status?(status)
    return {} if status == job.status
    raise Exceptions::UnprocessableEntity, "Dispatch job cannot move from '#{job.status}' to '#{status}'." if !DomServis::DispatchWorkflow.transition_allowed?(job.status, status)

    action_key = DomServis::DispatchWorkflow.action_for(job.status, status)
    raise Exceptions::UnprocessableEntity, "Use the take or assign action to move a dispatch job to '#{status}'." if action_key.blank?

    ensure_status_allowed!(status)
    ensure_action_allowed!(action_key)
    ensure_report_complete!(job) if status == 'done'

    DomServis::DispatchWorkflow.transition_attributes(status)
  end

  def job_update_params
    permitted_job_params
  end

  def apply_update!(job, updates)
    ensure_update_actions_allowed!(job, updates)
    status_updates  = updates.key?(:status) ? status_transition_updates!(job, updates[:status]) : {}
    tracked_changes = collect_tracked_changes(job, updates)

    job.update!(updates.merge(status_updates).merge(updated_by_id: current_user.id))

    tracked_changes.each do |event_type, meta|
      create_event!(job, event_type, meta)
    end

    create_untracked_changes_event!(job, tracked_changes.keys)

    tracked_changes
  end

  # Records the saved changes that none of the given specific events covers
  # (address, client, service, visit date and time, source, ...) as one
  # 'updated' event with the old and new value of each field. Nothing is
  # recorded when nothing changed.
  def create_untracked_changes_event!(job, tracked_event_types)
    changes = job.saved_changes.slice(*AUDITED_FIELDS).each_with_object({}) do |(field, (from, to)), memo|
      next if tracked_event_types.include?(FIELD_EVENT_TYPES[field])

      memo[field] = { from:, to: }
    end
    return if changes.blank?

    create_event!(job, 'updated', changes:)
  end

  def saved_status_change(job)
    return {} if !job.saved_change_to_status?

    { status: { from: job.status_before_last_save, to: job.status } }
  end

  def permitted_job_params
    params.permit(
      :assignee_id,
      :organization_id,
      :status,
      :priority,
      :visit_day,
      :service_type,
      :client_name,
      :client_phone,
      :address,
      :visit_date,
      :visit_time,
      :description,
      :comment,
      :source,
      :published_at,
      :taken_at,
      :completed_at,
      :cancelled_at,
      work_tags: []
    )
  end

  def collect_tracked_changes(job, updates)
    {}.tap do |changes|
      if updates[:priority].present? && updates[:priority] != job.priority
        changes['priority_changed'] = { from: job.priority, to: updates[:priority] }
      end

      if updates[:status].present? && updates[:status] != job.status
        changes['status_changed'] = { from: job.status, to: updates[:status] }
      end

      if updates[:visit_day].present? && updates[:visit_day] != job.visit_day
        changes['moved_weekday'] = { from: job.visit_day, to: updates[:visit_day] }
      end

      if updates[:comment].present? && updates[:comment] != job.comment
        changes['comment_added'] = { comment: updates[:comment], from: job.comment }
      end

      if updates.key?(:description) && updates[:description].to_s != job.description.to_s
        changes['description_updated'] = { description: updates[:description], from: job.description }
      end

      if updates.key?(:organization_id) && normalized_assignee_id(updates[:organization_id]) != normalized_assignee_id(job.organization_id)
        changes['organization_changed'] = { from: job.organization_id, to: updates[:organization_id] }
      end

      if updates.key?(:work_tags) && normalized_tag_names(updates[:work_tags]) != normalized_tag_names(job.work_tags)
        changes['tags_changed'] = { from: job.work_tags, to: updates[:work_tags] }
      end

    end
  end

  def create_event!(job, event_type, meta = {})
    DomServis::DispatchEvent.create!(
      dispatch_job: job,
      actor_user:   current_user,
      event_type:,
      meta:         meta,
    )
  end

  def deleted_job_snapshot(job)
    {
      job_code:      job.job_code,
      ticket_number: job.ticket&.number,
      status:        job.status,
      service_type:  job.service_type,
      address:       job.address,
      client_name:   job.client_name,
      assignee_name: job.assignee&.fullname,
      visit_date:    job.visit_date,
      visit_time:    job.visit_time,
    }
  end

  def ensure_dispatch_tags_exist!(tag_names)
    missing_tags = DomServis::DispatchTagCatalog.missing_names(tag_names)
    return if missing_tags.blank?

    raise Exceptions::UnprocessableEntity, "Dispatch tags must be created by a Dom-Servis or Zammad admin first: #{missing_tags.join(', ')}."
  end

  def normalized_tag_names(tag_names)
    DomServis::DispatchTagCatalog.normalize_names(tag_names).sort
  end

  def master_access?
    current_user.permissions?('dom_servis.master') && !dispatcher_access?
  end

  # Every job payload rendered by RendersModels (index, show, create, take,
  # update...) passes through here, so the client's contacts are removed for
  # masters who do not hold the job.
  def mask_sensitive_values(object_payload, object)
    redact_client_contacts(super, object)
  end

  # The "full" asset format bypasses mask_sensitive_values; the board does not
  # use it, so masters simply get the regular format.
  def drop_full_response_for_masters!
    return if dispatch_staff_access?

    params.delete(:full)
  end

  def dispatcher_access?
    current_user.permissions?('dom_servis.admin') || current_user.permissions?('dom_servis.dispatcher')
  end

  def ensure_action_allowed!(action_key)
    return true if DomServis::DispatchPolicy.action_allowed?(current_user, action_key)

    raise Exceptions::Forbidden, "Dispatch action '#{action_key}' is not allowed for the current role."
  end

  def ensure_status_allowed!(status_key)
    return true if DomServis::DispatchPolicy.status_allowed?(current_user, status_key)

    raise Exceptions::Forbidden, "Dispatch status '#{status_key}' is not allowed for the current role."
  end

  def ensure_fields_editable!(field_names)
    Array(field_names).each do |field_name|
      ensure_field_editable!(field_name)
    end
  end

  def ensure_field_editable!(field_name)
    return true if DomServis::DispatchPolicy.editable_field?(current_user, field_name)

    raise Exceptions::Forbidden, "Dispatch field '#{field_name}' is not editable for the current role."
  end

  def ensure_update_actions_allowed!(job, updates)
    updates = updates.to_h.deep_symbolize_keys
    return if updates.blank?

    if updates[:priority].present? && updates[:priority] != job.priority
      ensure_action_allowed!('change_priority')
    end

    if updates.key?(:assignee_id) && normalized_assignee_id(updates[:assignee_id]) != normalized_assignee_id(job.assignee_id)
      raise Exceptions::Forbidden, __('Dispatch assignee can only be changed through the assign action.')
    end

    if updates.key?(:comment) && updates[:comment].to_s != job.comment.to_s
      ensure_action_allowed!('add_comment')
    end

    ensure_schedule_update_allowed!(job, updates)
  end

  def ensure_schedule_update_allowed!(job, updates)
    visit_day_changed  = updates.key?(:visit_day) && updates[:visit_day].to_s != job.visit_day.to_s
    visit_date_changed = updates.key?(:visit_date) && updates[:visit_date].to_s != job.visit_date.to_s
    visit_time_changed = updates.key?(:visit_time) && updates[:visit_time].to_s != job.visit_time.to_s
    return if !visit_day_changed && !visit_date_changed && !visit_time_changed

    old_date = parse_dispatch_date(job.visit_date)
    new_date = parse_dispatch_date(updates[:visit_date].presence || job.visit_date)

    if visit_date_changed && (!old_date || !new_date || week_start_for(old_date) != week_start_for(new_date))
      ensure_action_allowed!('move_job_week')
      return
    end

    ensure_action_allowed!('move_job_day')
  end

  def normalized_assignee_id(value)
    return nil if value.blank?

    value.to_i
  end

  def parse_dispatch_date(value)
    return nil if value.blank?

    Date.parse(value.to_s)
  rescue ArgumentError
    nil
  end

  def week_start_for(date)
    date.beginning_of_week(:monday)
  end

  # A job is done only with a complete master report (decision 2026-10-24).
  def ensure_report_complete!(job)
    report = DomServis::DispatchReport.find_by(dispatch_job_id: job.id)
    return if report&.complete?

    missing = report ? report.missing : ['заполните отчёт: работы и запчасти с ценами, оплату, что сделано, рекомендации, фото или акт']
    raise Exceptions::UnprocessableEntity, "Заявку нельзя завершить без отчёта мастера: #{missing.join('; ')}."
  end

  def report_params
    params.permit(
      :work_summary, :recommendations, :payment_method, :amount_paid,
      items: %i[price_item_id kind name quantity unit price bought_by_master]
    ).to_h.with_indifferent_access
  end

  def ensure_report_editable!(job)
    raise Exceptions::UnprocessableEntity, 'Отчёт пишется по заявке, у которой есть мастер.' if job.status == 'pool'
    return if report_editable?(job)

    raise Exceptions::Forbidden, 'Отчёт закрытой заявки меняет только администратор.'
  end

  def report_editable?(job)
    return false if job.status == 'pool'
    return current_user.permissions?('dom_servis.admin') if %w[taken in_progress done].exclude?(job.status)

    dispatcher_access? || job.assignee_id == current_user.id
  end

  def report_finishable?(job)
    return false if %w[taken in_progress].exclude?(job.status)
    return false if !dispatcher_access? && job.assignee_id != current_user.id

    DomServis::DispatchPolicy.action_allowed?(current_user, 'set_status_done') && DomServis::DispatchPolicy.status_allowed?(current_user, 'done')
  end

  # Moves the job to done after its report was saved, through in_progress
  # when it was only taken. Returns the status change for the ticket note.
  def finish_job!(job)
    from = job.status
    (job.status == 'taken' ? %w[in_progress done] : %w[done]).each { |status| change_status!(job, status) }
    return {} if from == job.status

    { 'status_changed' => { from:, to: job.status } }
  end

  def change_status!(job, status)
    updates = status_transition_updates!(job, status)
    return if updates.blank?

    previous = job.status
    job.update!(updates.merge(updated_by_id: current_user.id))
    create_event!(job, 'status_changed', from: previous, to: status)
    create_untracked_changes_event!(job, %w[status_changed])
  end

  # Admins see every sum, the master of the job his own share, dispatchers
  # the sums of the client.
  def report_view(job)
    return :admin if current_user.permissions?('dom_servis.admin')
    return :master if job.assignee_id == current_user.id

    :base
  end

  def report_response(job)
    view = report_view(job)

    {
      report:          job.report&.payload(view:),
      status:          job.status,
      can_edit:        report_editable?(job),
      can_finish:      report_finishable?(job),
      evidence:        DomServis::DispatchReport.evidence_for?(job),
      rates:           report_rates(job, view),
      payment_methods: DomServis::DispatchReport::PAYMENT_METHODS.map { |id, label| { id:, label: } },
    }
  end

  def report_rates(job, view)
    case view
    when :admin
      { master_percent: DomServis::MasterRate.percent_for(job.assignee_id).to_f }.merge(
        DomServis::PartnerRate.terms_for(job.organization_id).then { |terms| { partner_percent: terms[:percent].to_f, partner_base: terms[:base] } }
      )
    when :master
      { master_percent: DomServis::MasterRate.percent_for(current_user.id).to_f }
    else
      {}
    end
  end

  def sync_backing_ticket!(job, changes: {}, strict: false, ensure_created: false)
    service_class =
      if ensure_created
        DomServis::Dispatch::BackingTicket::Create
      else
        DomServis::Dispatch::BackingTicket::SyncFromDispatch
      end

    service_class
      .new(dispatch_job: job, operator: current_user, changes: changes)
      .execute
    job.clear_ticket_sync_failure!
  rescue => e
    Rails.logger.error("[dom_servis.backing_ticket] sync failed for job=#{job.id}: #{e.class}: #{e.message}")
    raise if strict

    # The job keeps its change; the failure is shown on the board and
    # retried once automatically.
    job.record_ticket_sync_failure!(e)
    DomServis::BackingTicketResyncJob.set(wait: DomServis::BackingTicketResyncJob::RETRY_DELAY).perform_later(job.id)
  end
end

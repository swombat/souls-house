class GithubResidentImportsController < ApplicationController

  GENERAL_IMPORT_FAILURE = "Import request failed. Check the fine-grained connection, branch, model and portable_v1 manifest.".freeze

  require_feature_enabled :agents
  before_action :require_import_authority!
  before_action :set_import, only: [ :show, :approve, :refresh, :retry_activation, :move, :rename ]

  def new
    render_import
  end

  def show
    render_import
  end

  def create
    placement = chosen_placement
    if (refusal = Billing::BirthGate.import_refusal(current_account) ||
                  Agents::VmBirthPolicy.current.refusal(kind: :import, own_server: placement && placement == "own_server"))
      return redirect_to new_account_github_resident_import_path(current_account), inertia: { errors: { base: [ refusal ] } }
    end

    attrs = params.require(:github_resident_import).permit(:name, :model_id, :service_connection_id, :branch, :sync_strategy)
    attrs[:sync_strategy] ||= "existing"
    attrs[:placement] = placement
    connection = current_account.service_connections.find_by_public_id!(attrs.delete(:service_connection_id))
    raise Account::NotAuthorized unless connection.provider == "github" && connection.provisionable_by?(Current.user)
    raise ArgumentError, "Choose a supported model" unless (Chat::MODELS + HouseInference::Offering.models).any? { |model| model[:model_id] == attrs[:model_id] }
    Agents::GithubImportSource.new(connection, sync_strategy: attrs[:sync_strategy]).with_checkout(branch: attrs.delete(:branch)) do |_root, manifest, sha, branch|
      metadata = connection.credential_metadata
      raise ArgumentError, "Credential metadata changed" unless Services::GithubTokenAdapter.fingerprint(connection.credential_payload_hash["token"].to_s) == connection.credential_fingerprint
      # Old or rotated connections cannot lend a new token old scope claims.
      token_metadata = connection_metadata(connection)
      @import = current_account.github_resident_imports.create!(attrs.merge(service_connection: connection,
        requested_by: Current.user, repository: metadata.fetch("repository"), repository_id: metadata.fetch("repository_id"),
        branch: branch, commit_sha: sha, portable_home_id: manifest.fetch("identity_id"),
        credential_fingerprint: connection.credential_fingerprint, token_metadata: token_metadata,
        sync_configuration: attrs[:sync_strategy] == "standard" ? manifest.fetch("standard_sync", {}) : {}))
    end
    audit(:request_github_resident_import, @import, repository: @import.repository, commit_sha: @import.commit_sha)
    redirect_to account_github_resident_import_path(current_account, @import), notice: "Import requested. An authorized account manager must approve repository execution."
  rescue Account::NotAuthorized
    head :forbidden
  rescue Agents::GithubImportSource::Error => error
    # These messages are written for people (Git's own diagnostics never reach
    # them), so the person sees which check failed instead of a list to guess
    # through (2026-11-01: a missing validator read as "check your manifest").
    import_request_failed("Import request failed: #{error.message}.")
  rescue ActiveRecord::RecordInvalid => error
    # A home or a name another resident already holds are the refusals here
    # a person can act on from their own sentence; the rest stay general.
    held = error.record.is_a?(GithubResidentImport) &&
      (error.record.errors[:portable_home_id].first || name_taken_error(error.record))
    import_request_failed(held ? "Import request failed. #{held}" : GENERAL_IMPORT_FAILURE)
  rescue ArgumentError, KeyError
    import_request_failed(GENERAL_IMPORT_FAILURE)
  end

  def approve
    return head :forbidden unless @import.approvable_by?(Current.user)
    raise ArgumentError unless params[:confirmed].to_s == "true"
    @import.approve!(Current.user, review_revision: params[:review_revision])
    audit(:approve_github_resident_import, @import, repository: @import.repository, branch: @import.branch,
      commit_sha: @import.approved_commit_sha, credential_fingerprint: @import.approved_credential_fingerprint,
      approval_scope: "future_pushes_to_this_branch")
    redirect_to account_github_resident_import_path(current_account, @import), notice: "Repository execution approved. Import queued."
  rescue Account::NotAuthorized
    head :forbidden
  rescue GithubResidentImport::NameTaken => taken
    redirect_to account_github_resident_import_path(current_account, @import), alert: "Approval failed. #{taken.message}"
  rescue ArgumentError, ActiveRecord::RecordInvalid, Agents::GithubImportSource::Error
    redirect_to account_github_resident_import_path(current_account, @import), alert: "Approval failed. Review the current request and credential."
  end

  # The owner changes the name of a request that hasn't made a resident
  # (GithubResidentImport#rename!). It then waits for approval again.
  def rename
    return head :forbidden unless @import.approvable_by?(Current.user)
    @import.rename!(params.require(:name).to_s, by: Current.user)
    redirect_to account_github_resident_import_path(current_account, @import), notice: "Renamed. Approval is required again."
  rescue Account::NotAuthorized
    head :forbidden
  rescue GithubResidentImport::NameTaken => refused
    redirect_to account_github_resident_import_path(current_account, @import), alert: refused.message
  rescue ActiveRecord::RecordInvalid => error
    redirect_to account_github_resident_import_path(current_account, @import),
      alert: name_taken_error(error.record) || "Rename failed. Choose a name of up to 100 characters."
  rescue ActionController::ParameterMissing
    redirect_to account_github_resident_import_path(current_account, @import), alert: "Choose a name."
  end

  def retry_activation
    return head :forbidden unless @import.approvable_by?(Current.user)
    @import.retry_activation!(Current.user)
    audit(:retry_github_resident_import_activation, @import)
    redirect_to account_github_resident_import_path(current_account, @import), notice: "Activation retry queued."
  rescue Account::NotAuthorized
    head :forbidden
  rescue ArgumentError, Agent::RuntimeAvailability::Unavailable
    redirect_to account_github_resident_import_path(current_account, @import), alert: "Activation requires valid approval and operator runtime trust."
  end

  # A site admin moves a never-started import between the main server and
  # its own server (GithubResidentImport#move_to!).
  def move
    return head :forbidden unless Current.user.is_site_admin?
    destination = @import.move_to!(params.require(:destination).to_s, by: Current.user)
    label = destination == "own_server" ? "its own server" : "the main server"
    redirect_to account_github_resident_import_path(current_account, @import), notice: "Import moved to #{label}."
  rescue GithubResidentImport::MoveRefused => refused
    redirect_to account_github_resident_import_path(current_account, @import), alert: refused.message
  rescue ArgumentError, ActionController::ParameterMissing
    redirect_to account_github_resident_import_path(current_account, @import), alert: "Choose main server or its own server."
  end

  def refresh
    @import.refresh_review!(Current.user)
    audit(:refresh_github_resident_import_review, @import, commit_sha: @import.commit_sha)
    redirect_to account_github_resident_import_path(current_account, @import), notice: "Review refreshed. Account approval is required again."
  rescue Account::NotAuthorized
    head :forbidden
  rescue ArgumentError, ActiveRecord::RecordInvalid, Services::AdapterError, Agents::GithubImportSource::Error
    redirect_to account_github_resident_import_path(current_account, @import), alert: "Review refresh failed. Check the connection and existing identity."
  end

  private

  def import_request_failed(message)
    redirect_to new_account_github_resident_import_path(current_account), inertia: { errors: { base: [ message ] } }
  end

  # The name refusal's own sentence, never another validation's text.
  def name_taken_error(record)
    record.is_a?(GithubResidentImport) && record.name_holder_error
  end

  # Only a site admin chooses where an import goes; anyone else's request,
  # and an admin's that leaves "follow the site setting", follows the switch
  # as it stands when the import is admitted.
  def chosen_placement
    return unless Current.user.is_site_admin?

    value = params.dig(:github_resident_import, :placement).presence
    return if value.nil? || value == "site_setting"
    raise ArgumentError, "Choose main server or own server" unless GithubResidentImport::PLACEMENTS.include?(value)

    value
  end

  # Only for a site admin, and only while the import can still move.
  def move_props
    return unless @import && Current.user.is_site_admin?
    destination = @import.movable_to or return
    { url: move_account_github_resident_import_path(current_account, @import), destination:,
      label: destination == "own_server" ? "Move to its own server" : "Move to the main server" }
  end

  def placement_options
    return unless Current.user.is_site_admin?

    current = Agents::VmBirthPolicy.current.enabled? ? "its own server" : "the main server"
    {
      default: "site_setting",
      choices: [
        { value: "site_setting", label: "Follow the site setting (now #{current})" },
        { value: "main_server", label: "Main server" },
        { value: "own_server", label: "Its own server" }
      ]
    }
  end

  def require_import_authority!
    head :forbidden unless GithubResidentImport.requestable_by?(current_account, Current.user)
  end

  def set_import
    @import = current_account.github_resident_imports.find(params[:id])
  end

  def render_import
    can_manage_import = @import.present? && @import.approvable_by?(Current.user)
    render inertia: "agents/github-import", props: {
      account: current_account.as_json, github_import: import_props,
      connections: current_account.service_connections.connected.where(provider: "github").select { |connection|
        connection.provisionable_by?(Current.user)
      }.map { |connection| { id: connection.public_id, label: connection.display_label,
        repository: connection.credential_metadata["repository"], token_metadata: token_props(connection_metadata(connection)) } },
      models: (Chat::MODELS + HouseInference::Offering.models).map { |model| model.slice(:model_id, :label, :group) },
      sync_strategies: [ { value: "existing", label: "Keep existing sync" }, { value: "standard", label: "Use standard two-way Git sync" } ],
      placement_options: placement_options,
      submit_url: account_github_resident_imports_path(current_account),
      approve_url: can_manage_import ? approve_account_github_resident_import_path(current_account, @import) : nil,
      refresh_url: can_manage_import ? refresh_account_github_resident_import_path(current_account, @import) : nil,
      retry_activation_url: can_manage_import ? retry_activation_account_github_resident_import_path(current_account, @import) : nil,
      move: move_props,
      rename: can_manage_import && @import.renamable? ? { url: rename_account_github_resident_import_path(current_account, @import) } : nil,
      can_approve: can_manage_import,
      future_branch_trust_notice: GithubResidentImport::FUTURE_BRANCH_TRUST_NOTICE,
      runtime_trust_notice: @import ? @import.runtime_trust_notice : GithubResidentImport::RUNTIME_TRUST_NOTICE
    }
  end

  def import_props
    return unless @import
    connection = @import.service_connection
    current = connection.credential_payload.present? ? Services::GithubTokenAdapter.fingerprint(connection.credential_payload_hash["token"].to_s) : nil
    {
      id: @import.to_param, status: @import.status, name: @import.name, model_id: @import.model_id,
      repository: @import.repository, branch: @import.branch, commit_sha: @import.commit_sha,
      portable_home_id: @import.portable_home_id, home_profile: "portable_v1",
      sync_strategy: @import.sync_strategy, sync_auto_commit_paths: @import.sync_auto_commit_paths,
      placement: @import.placement,
      sync_append_only_paths: @import.sync_append_only_paths,
      sync_allow_destructive_paths: @import.sync_allow_destructive_paths,
      sync_protected_paths: @import.sync_auto_commit_paths, sync_shrink_minimum_ratio: 0.5,
      sync_health: @import.sync_health_props,
      review_revision: @import.review_revision,
      token_metadata: token_props(@import.token_metadata), approved_commit_sha: @import.approved_commit_sha,
      current_token_metadata: token_props(connection_metadata(connection)),
      credential_fingerprint: @import.credential_fingerprint&.first(12),
      current_credential_fingerprint: current&.first(12),
      approved_credential_fingerprint: @import.approved_credential_fingerprint&.first(12),
      credential_changed: current != @import.credential_fingerprint,
      approved_at: @import.approved_at&.iso8601, approved_by_name: @import.approved_by&.display_name,
      observed_branch_sha_at_approval: @import.observed_branch_sha_at_approval,
      approval_valid: @import.approval_error.nil?, approval_error: @import.approval_error,
      last_error: @import.last_error,
      agent_edit_url: @import.agent ? edit_account_agent_path(current_account, @import.agent) : nil
    }
  end

  def token_props(metadata)
    metadata.slice("token_kind", "oauth_scopes", "authority_source", "authority_summary").merge(
      "token_kind" => metadata["token_kind"] || "unknown",
      "warnings" => Array(metadata["authority_warnings"]))
  end

  def connection_metadata(connection)
    metadata = connection.credential_metadata.to_h
    token = connection.credential_payload_hash["token"]
    reliable = metadata["authority_fingerprint"] == Services::GithubTokenAdapter.fingerprint(token.to_s)
    Services::GithubTokenAdapter.authority_metadata(token).merge(
      reliable ? metadata.slice("oauth_scopes", "authority_source", "authority_summary", "authority_warnings") : {})
  end

end

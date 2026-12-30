# Residents reach Google through here (see Services::GoogleRelay). The Google
# method, address and headers travel in X-Google-* headers and the body goes as
# application/octet-stream, so Rails never parses a person's mail or files into
# params, and never logs them.
class Api::V1::ServiceConnectionGoogleRequestsController < ActionController::API

  include ApiAuthentication

  before_action -> { response.headers["Cache-Control"] = "no-store" }

  def create
    return render_error("A resident API key is required", :forbidden) unless current_api_agent
    return render_error("Send the body as application/octet-stream", :unsupported_media_type) unless request.media_type == "application/octet-stream"

    connection = current_api_agent.service_connections
      .merge(AgentServiceAccess.effective)
      .where(provider: "google_workspace")
      .find_by_public_id!(params[:service_connection_id])
    return render_reauthorization(connection) if connection.status == "reauthorizing"
    return render_error("This service connection is not currently connected", :conflict) unless connection.status == "connected"

    result = Services::GoogleRelay.call(
      connection: connection,
      http_method: request.headers["X-Google-Method"],
      url: request.headers["X-Google-Url"],
      headers: forwarded_headers,
      body: request.body,
      body_length: request.content_length
    )
    # The status travels in a header: a 401 or 404 of Google's must not read as the house's own.
    response.headers["X-Google-Status"] = result.status.to_s
    result.headers.each { |name, value| response.headers["X-Google-#{name}"] = value }
    response.headers["Content-Type"] = "application/octet-stream"
    response.headers["Content-Length"] = result.file.size.to_s
    self.response_body = Services::GoogleRelay::Body.new(result.file)
  rescue Services::GoogleRelay::Refused => e
    render_error(e.message, :forbidden)
  rescue Services::GoogleRelay::TooLarge => e
    render_error(e.message, :content_too_large)
  rescue Services::GoogleWorkspaceAdapter::ReauthorizationRequired
    render_reauthorization(connection)
  rescue Services::AdapterError => e
    render_error(e.message, :bad_gateway)
  rescue Net::OpenTimeout, Net::ReadTimeout, SocketError, SystemCallError, OpenSSL::SSL::SSLError, EOFError => e
    render_error("Google could not be reached (#{e.class}). If this was a change, check whether it happened before repeating it.", :bad_gateway)
  end

  private

  def forwarded_headers
    (Services::GoogleRelay::REQUEST_HEADERS + [ "Content-Type" ]).index_with { |name| request.headers["X-Google-#{name}"] }
  end

  def render_reauthorization(connection)
    render json: {
      error: "provider_reauth_required",
      message: Services::GoogleWorkspaceAdapter::REAUTHORIZATION_MESSAGE,
      connection_id: connection.public_id,
      last_good_refresh: connection.last_refreshed_at&.utc&.iso8601
    }, status: :conflict
  end

  def render_error(message, status)
    render json: { error: message }, status: status
  end

end

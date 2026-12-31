module Api
  module V1
    class TelegramMessagesController < BaseController

      MAX_MESSAGE_LENGTH = 4_000
      MAX_CAPTION_LENGTH = 1_024
      MAX_MEDIA_SIZE = 50.megabytes
      MAX_PHOTO_SIZE = 10.megabytes
      PHOTO_CONTENT_TYPES = %w[image/jpeg image/png].freeze
      PHOTO_FALLBACK_EXCLUSIONS = [ "blocked", "chat not found" ].freeze
      # Never reached Telegram, or reached it and got no readable answer back.
      CONNECT_ERRORS = [ Net::OpenTimeout, SocketError, Errno::ECONNREFUSED, Errno::EHOSTUNREACH, Errno::ENETUNREACH ].freeze
      NO_ANSWER_ERRORS = [ Timeout::Error, SystemCallError, IOError, OpenSSL::SSL::SSLError, Net::HTTPBadResponse, JSON::ParserError ].freeze

      def create
        return render json: { error: "Telegram messaging is only available to resident API keys" }, status: :forbidden unless current_api_agent
        return render json: { error: "Telegram is not configured for this resident" }, status: :unprocessable_entity unless current_api_agent.telegram_configured?

        text = params[:text].to_s.strip
        media = params[:media]
        return render json: { error: "text or media is required" }, status: :unprocessable_entity if text.blank? && media.blank?
        return render json: { error: "media must be an uploaded file" }, status: :unprocessable_entity if media.present? && !media.respond_to?(:tempfile)

        maximum_length = media.present? ? MAX_CAPTION_LENGTH : MAX_MESSAGE_LENGTH
        label = media.present? ? "caption" : "text"
        return render json: { error: "#{label} is too long (max #{maximum_length} characters)" }, status: :unprocessable_entity if text.length > maximum_length
        return render json: { error: "media is too large (max 50 MB)" }, status: :unprocessable_entity if media.present? && media.size > MAX_MEDIA_SIZE

        subscriptions = target_subscriptions
        return render json: { error: "No matching active Telegram subscribers for this resident" }, status: :not_found if subscriptions.empty?

        @runtime_interaction = if params[:runtime_run_id].present?
          current_api_agent.agent_runtime_interactions.find_by(run_id: params[:runtime_run_id], trigger_kind: "telegram")
        end

        content_type = detected_content_type(media) if media.present?
        media_kind = media_kind_for(media, content_type) if media.present?
        safeguard_check = SafeguardResponseCheck.new(agent: current_api_agent, text: text).call
        delivered = []
        blocked = []
        failures = []
        safeguard_detections = []

        subscriptions.each do |subscription|
          begin
            # Before anything is sent to a group, the safeguard notice included.
            raise TelegramNotifiable::TelegramGroupNotAllowed, "group is not allowed" if subscription.group? && !subscription.deliverable?

            if safeguard_check.detected?
              detection = deliver_safeguard_response(
                subscription,
                text,
                safeguard_check,
                media,
                media_kind,
                content_type
              )
              safeguard_detections << detection.to_param if detection
            else
              deliver_outbound_response(subscription, text, media, media_kind, content_type)
            end
            delivered << subscriber_json(subscription)
          rescue TelegramNotifiable::TelegramError => e
            if e.message.include?("blocked") || e.message.include?("chat not found")
              subscription.mark_blocked!
              blocked << subscriber_json(subscription)
            else
              failures << subscriber_json(subscription).merge(error: e.message)
            end
          end
        end

        status = failures.any? ? :bad_gateway : :created
        render json: {
          delivered: delivered,
          blocked: blocked,
          failures: failures,
          safeguard_detections: safeguard_detections
        }, status: status
      end

      private

      def target_subscriptions
        # reply_to may name a direct thread or an allowed group (#596);
        # "all" and name matching only ever reach direct subscribers.
        return [ current_api_agent.telegram_threads.active.includes(user: :profile).find(params[:reply_to]) ] if params[:reply_to].present?

        scope = current_api_agent.telegram_subscriptions.active.includes(user: :profile)

        target = params[:recipient].presence || params[:to].presence
        needle = target.to_s.downcase.strip
        return scope.to_a if needle.blank? || needle == "all"

        scope.select do |subscription|
          user = subscription.user
          candidates = [
            subscription.telegram_username,
            user.email_address,
            user.first_name,
            user.last_name,
            user.full_name,
            user.profile&.first_name,
            user.profile&.last_name,
            user.profile&.full_name
          ].compact.map { |value| value.to_s.downcase }
          candidates.any? { |value| value.include?(needle) }
        end
      end

      def subscriber_json(subscription)
        return group_json(subscription) if subscription.group?

        user = subscription.user
        {
          user_id: user.to_param,
          thread_id: subscription.to_param,
          name: user.full_name.presence || user.email_address,
          email: user.email_address,
          telegram_username: subscription.telegram_username
        }
      end

      def group_json(group)
        { thread_id: group.to_param, chat_kind: "group", name: group.subscriber_name }
      end

      def deliver_outbound_response(subscription, text, media, media_kind, content_type, sender_name: current_api_agent.name)
        # Serialize delivery accounting against this turn's completion, never
        # against another turn in the same thread. A recipient/all send may
        # reach other threads, but only its triggering thread gets the link.
        # The lock spans transport (including media) so completion cannot race
        # receipt storage. Stale inherited correlation must never block delivery.
        if @runtime_interaction
          return @runtime_interaction.with_lock do
            deliver_linked_response(subscription, text, media, media_kind, content_type, sender_name: sender_name)
          end
        end
        deliver_linked_response(subscription, text, media, media_kind, content_type, sender_name: sender_name)
      end

      def deliver_linked_response(subscription, text, media, media_kind, content_type, sender_name:)
        # Checked again here, before the message is stored; the send itself
        # checks once more at the HTTP boundary (TelegramNotifiable).
        raise TelegramNotifiable::TelegramGroupNotAllowed, "group is not allowed" if subscription.group? && !subscription.deliverable?

        message = build_outbound_message(
          subscription,
          text,
          media,
          media_kind,
          content_type,
          sender_name: sender_name
        )
        result = send_outbound_message(subscription, text, message, media)
        record_outbound_message(message, result)
        message
      rescue TelegramNotifiable::TelegramError
        message&.destroy!
        raise
      ensure
        # with_lock defers Active Storage's after-commit upload until the
        # transport has read this IO. Leave it at the start for that upload.
        media.tempfile.rewind if media.present? && !media.tempfile.closed?
      end

      def build_outbound_message(subscription, text, media, media_kind, content_type, sender_name:)
        message = subscription.telegram_messages.build(
          role: "assistant",
          text: text.presence || media_placeholder(media_kind, media.original_filename),
          caption: text.presence,
          media_kind: media_kind,
          media_status: ("ready" if media.present?),
          media_metadata: media.present? ? media_metadata(media, content_type) : {},
          sender_name: sender_name,
          agent_runtime_interaction: (@runtime_interaction if @runtime_interaction && !@runtime_interaction.finished_at &&
            @runtime_interaction.conversation_obfuscated_id == subscription.to_param),
          sent_at: Time.current
        )

        if media.present?
          media.tempfile.rewind
          message.media.attach(
            io: media.tempfile,
            filename: media.original_filename,
            content_type: content_type,
            identify: false
          )
        end

        message.save!
        message
      end

      def send_outbound_message(subscription, text, message, media)
        escaped_text = ERB::Util.html_escape(text)
        reply = group_reply_parameters(subscription)
        unless message.media.attached?
          return telegram_answer do
            current_api_agent.telegram_send_message(subscription.telegram_chat_id, escaped_text, **(reply ? { reply_parameters: reply } : {}))
          end
        end

        upload_options = {
          filename: message.media.filename.to_s,
          content_type: message.media.content_type,
          caption: escaped_text.presence,
          reply_parameters: reply
        }

        telegram_answer do
          if message.photo?
            current_api_agent.telegram_send_photo(subscription.telegram_chat_id, media.tempfile, **upload_options)
          else
            current_api_agent.telegram_send_document(subscription.telegram_chat_id, media.tempfile, **upload_options)
          end
        end
      rescue TelegramNotifiable::TelegramError => error
        raise unless message.photo? && retry_photo_as_document?(error)

        message.update!(
          media_kind: "document",
          text: text.presence || media_placeholder("document", message.media.filename.to_s)
        )
        telegram_answer { current_api_agent.telegram_send_document(subscription.telegram_chat_id, media.tempfile, **upload_options) }
      end

      # Trouble reaching Telegram is one subscriber's failure, like a refusal,
      # so the rest still get theirs and the caller learns who did not. Without
      # an answer the message may have arrived, and the resident is told so.
      def telegram_answer(what = "the message")
        yield
      rescue *CONNECT_ERRORS
        raise TelegramNotifiable::TelegramError, "Telegram could not be reached; #{what} was not sent"
      rescue *NO_ANSWER_ERRORS
        raise TelegramNotifiable::TelegramError, "Telegram did not answer; #{what} may or may not have arrived"
      end

      # In a group the resident answers the message its turn was woken for:
      # the last message that turn included, not whatever arrived since
      # (Mira's review of #598). Only a send outside any turn falls back to the
      # latest message addressed to it.
      def group_reply_parameters(subscription)
        return unless subscription.group?

        target = turn_reply_target(subscription) ||
          subscription.telegram_messages.where(role: "user", addressed: true).where.not(telegram_message_id: nil).order(:id).last
        return unless target&.telegram_message_id

        { message_id: target.telegram_message_id, allow_sending_without_reply: true }
      end

      def turn_reply_target(subscription)
        interactions = current_api_agent.agent_runtime_interactions
          .where(session_id: "#{current_api_agent.uuid}-telegram-#{subscription.id}")
          .where.not(last_included_message_id: nil)
        interaction = interactions.active.order(:id).last || interactions.order(:id).last
        return unless interaction

        # A wake also carries the group's conversation around the mention;
        # the answer goes to the last message in it addressed to the resident.
        subscription.telegram_messages
          .where(role: "user", addressed: true)
          .where("id <= ?", interaction.last_included_message_id)
          .order(:id).last
      end

      def record_outbound_message(message, result)
        telegram_message = result["result"] || {}
        message.update!(
          telegram_message_id: telegram_message["message_id"],
          sent_at: telegram_message["date"] ? Time.zone.at(telegram_message["date"]) : Time.current
        )
      end

      def deliver_safeguard_response(subscription, text, check, media, media_kind, content_type)
        detection = begin
          create_safeguard_detection(subscription, text, check)
        rescue ActiveRecord::ActiveRecordError => e
          Rails.logger.warn "[TelegramMessagesController] safeguard record failed open: #{e.class}: #{e.message}"
          deliver_outbound_response(subscription, text, media, media_kind, content_type)
          return
        end

        notice_html = SafeguardNoticeRenderer.for_person(current_api_agent)
        notice_buttons = { inline_keyboard: [ [
          { text: "Reset again", callback_data: "safeguard_reset:#{subscription.to_param}" },
          { text: "What this means", url: safeguard_explanation_url }
        ] ] }
        notice_result = telegram_answer("your message was held back, and the notice before it") do
          current_api_agent.telegram_send_message(subscription.telegram_chat_id, notice_html, reply_markup: notice_buttons)
        end
        record_platform_message(
          subscription,
          ActionView::Base.full_sanitizer.sanitize(notice_html),
          notice_result,
          sender_name: "souls.house"
        )

        subscription.update!(
          pending_safeguard_detection: detection,
          runtime_session_generation: subscription.runtime_session_generation + 1
        )
        begin
          output_message = deliver_outbound_response(
            subscription,
            text,
            media,
            media_kind,
            content_type,
            sender_name: "souls.house"
          )
          detection.update!(telegram_message: output_message)
        ensure
          SafeguardColdOfferJob.perform_later(detection)
        end
        detection
      end

      def create_safeguard_detection(subscription, text, check)
        current_api_agent.safeguard_detections.create!(
          agent_runtime_interaction: active_runtime_interaction_for(subscription),
          channel: "telegram",
          provider: Agents::Sandbox.chaos_provider_for(current_api_agent),
          model: Agents::Sandbox.chaos_model_for(current_api_agent),
          response_text: text,
          prefilter_reason: check.prefilter_reason,
          classifier_verdict: check.classifier_verdict,
          classifier_reason: check.classifier_reason,
          detector_version: check.detector_version
        )
      end

      def active_runtime_interaction_for(subscription)
        current_api_agent.agent_runtime_interactions.active.find_by(
          session_id: "#{current_api_agent.uuid}-telegram-#{subscription.id}"
        )
      end

      def safeguard_explanation_url
        URI.join(
          Rails.configuration.x.public_url.presence || request.base_url,
          SafeguardNoticeRenderer::EXPLANATION_PATH
        ).to_s
      end

      def record_platform_message(subscription, text, result, sender_name:)
        telegram_message = result["result"] || {}
        subscription.telegram_messages.create!(
          role: "assistant",
          text: text,
          sender_name: sender_name,
          telegram_message_id: telegram_message["message_id"],
          sent_at: telegram_message["date"] ? Time.zone.at(telegram_message["date"]) : Time.current
        )
      end

      def media_kind_for(media, content_type)
        return "photo" if PHOTO_CONTENT_TYPES.include?(content_type) && media.size <= MAX_PHOTO_SIZE

        "document"
      end

      def detected_content_type(media)
        media.tempfile.rewind
        Marcel::MimeType.for(
          media.tempfile,
          name: media.original_filename,
          declared_type: media.content_type
        )
      ensure
        media.tempfile.rewind
      end

      def media_metadata(media, content_type)
        {
          "content_type" => content_type,
          "byte_size" => media.size,
          "filename" => media.original_filename
        }
      end

      def media_placeholder(kind, filename)
        return "[Photo]" if kind == "photo"

        "[Document: #{filename}]"
      end

      def retry_photo_as_document?(error)
        description = error.message.downcase
        description.include?("bad request") &&
          PHOTO_FALLBACK_EXCLUSIONS.none? { |reason| description.include?(reason) }
      end

    end
  end
end

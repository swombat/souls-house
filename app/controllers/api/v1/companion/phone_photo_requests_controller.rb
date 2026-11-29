module Api
  module V1
    module Companion
      # Device-facing API for a phone to acknowledge, decline, or publish a
      # captured photo for a resident's foreground photo request. Authenticated
      # strictly by the phone's current device credential, rechecked inside the
      # device lock so credential rotation takes effect immediately.
      class PhonePhotoRequestsController < ActionController::API

        before_action { response.headers["Cache-Control"] = "no-store" }
        before_action :authenticate_phone!
        before_action :find_request!

        def ack
          @photo_request.acknowledge!(device: @device, credential_digest: @credential_digest)
          render json: { request_id: @photo_request.obfuscated_id, state: @photo_request.state,
            shown_at: @photo_request.shown_at&.iso8601(3) }, status: :ok
        rescue PhonePhotoRequest::Refused => error
          render json: { code: error.code }, status: error.status
        end

        def decline
          @photo_request.decline!(device: @device, credential_digest: @credential_digest)
          render json: { request_id: @photo_request.obfuscated_id, state: @photo_request.state }, status: :ok
        rescue PhonePhotoRequest::Refused => error
          render json: { code: error.code }, status: error.status
        end

        def photo
          file = params[:file]
          return render json: { code: "file_required" }, status: :unprocessable_entity unless file.is_a?(ActionDispatch::Http::UploadedFile)
          return render json: { code: "too_large" }, status: :content_too_large if file.size > PhonePhotoRequest::MAX_PHOTO_BYTES

          # Sniff the bytes rather than trusting the multipart content type.
          sniffed = sniff_image(file)
          return render json: { code: "unsupported_type" }, status: :unsupported_media_type unless sniffed

          file.content_type = sniffed
          result = @photo_request.publish_photo!(device: @device, file: file, caption: params[:caption],
            credential_digest: @credential_digest)
          if result.duplicate?
            render json: { request_id: @photo_request.obfuscated_id, state: "completed",
              message_id: result.message.to_param, duplicate: true }, status: :ok
          else
            render json: { request_id: @photo_request.obfuscated_id, state: "completed",
              message_id: result.message.to_param }, status: :created
          end
        rescue PhonePhotoRequest::Refused => error
          render json: { code: error.code }, status: error.status
        end

        private

        def authenticate_phone!
          token = request.authorization.to_s.delete_prefix("Bearer ")
          @device = CompanionDevice.authenticate(token)
          return render json: { code: "unauthorized" }, status: :unauthorized unless @device
          return render json: { code: "not_phone" }, status: :forbidden unless @device.phone?

          @credential_digest = CompanionDevice.digest(token)
        end

        def find_request!
          @photo_request = PhonePhotoRequest.where(companion_device: @device).find(params[:id])
        rescue ActiveRecord::RecordNotFound
          render json: { code: "not_found" }, status: :not_found
        end

        def sniff_image(file)
          file.tempfile.rewind
          head = file.tempfile.read(12).to_s.b
          file.tempfile.rewind
          if head.start_with?("\xFF\xD8\xFF".b) then "image/jpeg"
          elsif head.start_with?("\x89PNG\r\n\x1A\n".b) then "image/png"
          elsif head.start_with?("RIFF".b) && head[8, 4] == "WEBP".b then "image/webp"
          end
        end

      end
    end
  end
end

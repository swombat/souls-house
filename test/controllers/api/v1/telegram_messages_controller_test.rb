require "test_helper"
require "ostruct"

module Api
  module V1
    class TelegramMessagesControllerTest < ActionDispatch::IntegrationTest

      setup do
        @user = users(:confirmed_user)
        @agent = agents(:research_assistant)
        @agent.update!(telegram_bot_token: "123:ABC", telegram_bot_username: "test_bot")
        @api_key = ApiKey.generate_for(@user, name: "Agent Telegram", agent: @agent)
        @token = @api_key.raw_token
        @subscriber = users(:user_1)
        @subscriber.profile.update!(first_name: "Daniel", last_name: "Tester")
        @subscription = @agent.telegram_subscriptions.create!(user: @subscriber, telegram_chat_id: 111)
      end

      test "agent-scoped key sends telegram message to matching subscriber" do
        posts = []
        fake_ok = OpenStruct.new(body: { "ok" => true, "result" => { "message_id" => 77, "date" => Time.current.to_i } }.to_json)

        Net::HTTP.stub :post, ->(uri, body, headers) { posts << [ uri, JSON.parse(body), headers ]; fake_ok } do
          post api_v1_telegram_messages_url,
            params: { recipient: "daniel", text: "Hello <friend>" },
            headers: { "Authorization" => "Bearer #{@token}" }
        end

        assert_response :created
        json = JSON.parse(response.body)
        assert_equal [ @subscriber.email_address ], json["delivered"].map { |recipient| recipient["email"] }
        assert_empty json["blocked"]
        assert_empty json["failures"]
        assert_equal 1, posts.length
        assert_equal "https://api.telegram.org/bot#{@agent.telegram_bot_token}/sendMessage", posts.first[0].to_s
        assert_equal 111, posts.first[1]["chat_id"]
        assert_equal "Hello &lt;friend&gt;", posts.first[1]["text"]
        telegram_message = @subscription.telegram_messages.last
        assert_equal "assistant", telegram_message.role
        assert_equal "Hello <friend>", telegram_message.text
        assert_equal 77, telegram_message.telegram_message_id
        assert_equal({}, telegram_message.media_metadata)
      end

      test "a reply goes to its own thread and nobody else" do
        other = @agent.telegram_subscriptions.create!(user: @user, telegram_chat_id: 222)
        fake_ok = OpenStruct.new(body: { "ok" => true, "result" => { "message_id" => 78 } }.to_json)

        Net::HTTP.stub :post, fake_ok do
          post api_v1_telegram_messages_url,
            params: { reply_to: @subscription.to_param, text: "Thread reply" },
            headers: { "Authorization" => "Bearer #{@token}" }
        end

        assert_response :created
        assert_equal [ @subscription.to_param ], response.parsed_body["delivered"].map { |thread| thread["thread_id"] }
        assert_equal "Thread reply", @subscription.telegram_messages.last.text
        assert_empty other.telegram_messages

        neighbour = Agent.create!(account: @agent.account, name: "Neighbour", system_prompt: "test", telegram_bot_token: "9:Z", telegram_bot_username: "n_bot")
        theirs = neighbour.telegram_subscriptions.create!(user: @subscriber, telegram_chat_id: 111)
        post api_v1_telegram_messages_url, params: { reply_to: theirs.to_param, text: "Not my thread" },
          headers: { "Authorization" => "Bearer #{@token}" }
        assert_response :not_found
      end

      test "when Telegram doesn't answer for one person, the others still get the message and the reply says who didn't" do
        other = @agent.telegram_subscriptions.create!(user: @user, telegram_chat_id: 222)
        ok = OpenStruct.new(body: { "ok" => true, "result" => { "message_id" => 90 } }.to_json)
        gateway_page = OpenStruct.new(body: "<html>502 Bad Gateway</html>")

        { Net::ReadTimeout => "may or may not have arrived", Errno::ECONNREFUSED => "was not sent",
          gateway_page => "may or may not have arrived" }.each do |trouble, wording|
          TelegramMessage.delete_all
          answer = lambda do |_uri, body, _headers|
            next ok if JSON.parse(body)["chat_id"] == 222
            trouble.is_a?(Class) ? raise(trouble) : trouble
          end
          Net::HTTP.stub :post, answer do
            post api_v1_telegram_messages_url, params: { recipient: "all", text: "Both" },
              headers: { "Authorization" => "Bearer #{@token}" }
          end

          assert_response :bad_gateway
          assert_equal [ other.to_param ], response.parsed_body["delivered"].map { |thread| thread["thread_id"] }
          failure = response.parsed_body["failures"].sole
          assert_equal @subscription.to_param, failure["thread_id"]
          assert_includes failure["error"], wording
          assert_empty @subscription.telegram_messages, "nothing unconfirmed stays in the thread as said"
          assert_equal 1, other.telegram_messages.count
          assert_not @subscription.reload.blocked?
        end
      end

      test "a person who blocked the bot is marked blocked and not written to again" do
        refused = OpenStruct.new(body: { "ok" => false, "description" => "Forbidden: bot was blocked by the user" }.to_json)
        Net::HTTP.stub :post, refused do
          post api_v1_telegram_messages_url, params: { recipient: "daniel", text: "Hello" },
            headers: { "Authorization" => "Bearer #{@token}" }
        end
        assert_response :created
        assert_equal [ @subscription.to_param ], response.parsed_body["blocked"].map { |thread| thread["thread_id"] }
        assert_empty response.parsed_body["delivered"]
        assert_empty @subscription.telegram_messages

        post api_v1_telegram_messages_url, params: { recipient: "daniel", text: "Hello" },
          headers: { "Authorization" => "Bearer #{@token}" }
        assert_response :not_found
      end

      test "text and media-only replies link to their exact Telegram turn" do
        run = telegram_run
        neighbouring_turn = telegram_run
        fake_ok = OpenStruct.new(body: { "ok" => true, "result" => { "message_id" => 78 } }.to_json)
        Net::HTTP.stub :post, fake_ok do
          post api_v1_telegram_messages_url,
            params: { reply_to: @subscription.to_param, text: "Thread reply", runtime_run_id: run.run_id },
            headers: { "Authorization" => "Bearer #{@token}" }
        end
        assert_response :created
        assert_equal run.id, @subscription.telegram_messages.last.agent_runtime_interaction_id
        fake_ok = OpenStruct.new(body: { "ok" => true, "result" => { "message_id" => 79 } }.to_json)
        capture_multipart_requests(fake_ok) do
          post api_v1_telegram_messages_url,
            params: { reply_to: @subscription.to_param, media: fixture_file_upload("test.txt", "text/plain"), runtime_run_id: run.run_id },
            headers: { "Authorization" => "Bearer #{@token}" }
        end
        assert_response :created
        assert_equal 2, run.linked_telegram_messages.where.not(telegram_message_id: nil).count
        assert_empty neighbouring_turn.linked_telegram_messages
      end

      test "recipient sends link only the triggering thread and stale or unknown runs still deliver unlinked" do
        run = telegram_run
        other = @agent.telegram_subscriptions.create!(user: @user, telegram_chat_id: 222)
        fake_ok = OpenStruct.new(body: { "ok" => true, "result" => { "message_id" => 78 } }.to_json)
        Net::HTTP.stub :post, fake_ok do
          post api_v1_telegram_messages_url,
            params: { recipient: "all", text: "Both", runtime_run_id: run.run_id },
            headers: { "Authorization" => "Bearer #{@token}" }
        end
        assert_response :created
        assert_equal run.id, @subscription.telegram_messages.last.agent_runtime_interaction_id
        assert_nil other.telegram_messages.last.agent_runtime_interaction_id
        run.update!(finished_at: Time.current)
        [ run.run_id, SecureRandom.uuid ].each_with_index do |stale_id, index|
          receipt_id = 79 + index
          fake_ok = OpenStruct.new(body: { "ok" => true, "result" => { "message_id" => receipt_id } }.to_json)
          Net::HTTP.stub :post, fake_ok do
            post api_v1_telegram_messages_url,
              params: { reply_to: @subscription.to_param, text: "Late", runtime_run_id: stale_id },
              headers: { "Authorization" => "Bearer #{@token}" }
          end
          assert_response :created
          assert_nil @subscription.telegram_messages.last.agent_runtime_interaction_id
          assert_equal receipt_id, @subscription.telegram_messages.last.telegram_message_id
        end
        assert_equal 1, run.linked_telegram_messages.count
      end

      test "completion between correlation lookup and send still delivers media unlinked" do
        run = telegram_run
        fake_ok = OpenStruct.new(body: { "ok" => true, "result" => { "message_id" => 79 } }.to_json)
        completing_check = lambda do |**_options|
          run.update!(finished_at: Time.current)
          OpenStruct.new(call: OpenStruct.new(detected?: false))
        end
        SafeguardResponseCheck.stub :new, completing_check do
          capture_multipart_requests(fake_ok) do
            post api_v1_telegram_messages_url,
              params: { reply_to: @subscription.to_param, media: fixture_file_upload("test.txt", "text/plain"), runtime_run_id: run.run_id },
              headers: { "Authorization" => "Bearer #{@token}" }
          end
        end
        assert_response :created
        message = @subscription.telegram_messages.last
        assert_nil message.agent_runtime_interaction_id
        assert_equal 79, message.telegram_message_id
        assert message.media.attached?
        assert_empty run.linked_telegram_messages
      end

      test "failed sends do not leave a delivered reply for the turn" do
        run = telegram_run
        fake_failed = OpenStruct.new(body: { "ok" => false, "description" => "Bad Request" }.to_json)
        Net::HTTP.stub :post, fake_failed do
          post api_v1_telegram_messages_url,
            params: { reply_to: @subscription.to_param, text: "Not sent", runtime_run_id: run.run_id },
            headers: { "Authorization" => "Bearer #{@token}" }
        end
        assert_response :bad_gateway
        assert_empty run.linked_telegram_messages
        assert_empty @subscription.telegram_messages
      end

      test "agent-scoped key sends an attached image as a Telegram photo" do
        fake_ok = OpenStruct.new(body: { "ok" => true, "result" => { "message_id" => 79 } }.to_json)

        requests = capture_multipart_requests(fake_ok) do
          post api_v1_telegram_messages_url,
            params: {
              recipient: "daniel",
              text: "A <bright> thing",
              media: fixture_file_upload("test_image.png", "image/png")
            },
            headers: { "Authorization" => "Bearer #{@token}" }
        end

        assert_response :created
        assert_equal 1, requests.length
        request = requests.first
        assert_equal "/bot#{@agent.telegram_bot_token}/sendPhoto", request.path
        assert_match %r{\Amultipart/form-data\z}, request.content_type
        assert_equal "111", multipart_field(request, "chat_id")
        assert_equal "A &lt;bright&gt; thing", multipart_field(request, "caption")
        assert_equal "HTML", multipart_field(request, "parse_mode")

        media = multipart_part(request, "photo")
        assert_respond_to media[1], :read
        assert_equal "test_image.png", media[2][:filename]
        assert_equal "image/png", media[2][:content_type]

        telegram_message = @subscription.telegram_messages.last
        assert_equal "photo", telegram_message.media_kind
        assert_equal "ready", telegram_message.media_status
        assert_equal "A <bright> thing", telegram_message.text
        assert telegram_message.media.attached?
      end

      test "agent-scoped key sends an attachment without text" do
        fake_ok = OpenStruct.new(body: { "ok" => true, "result" => { "message_id" => 80 } }.to_json)

        requests = capture_multipart_requests(fake_ok) do
          post api_v1_telegram_messages_url,
            params: {
              recipient: "daniel",
              media: fixture_file_upload("test.txt", "text/plain")
            },
            headers: { "Authorization" => "Bearer #{@token}" }
        end

        assert_response :created
        request = requests.first
        assert_equal "/bot#{@agent.telegram_bot_token}/sendDocument", request.path
        assert_nil multipart_field(request, "caption")

        media = multipart_part(request, "document")
        assert_respond_to media[1], :read
        assert_equal "test.txt", media[2][:filename]
        assert_equal "text/plain", media[2][:content_type]

        telegram_message = @subscription.telegram_messages.last
        assert_equal "document", telegram_message.media_kind
        assert_equal "[Document: test.txt]", telegram_message.text
        assert telegram_message.media.attached?
      end

      test "retries a rejected photo once as a document" do
        responses = [
          OpenStruct.new(body: { "ok" => false, "description" => "Bad Request: PHOTO_INVALID_DIMENSIONS" }.to_json),
          OpenStruct.new(body: { "ok" => true, "result" => { "message_id" => 81 } }.to_json)
        ]

        requests = capture_multipart_requests(*responses) do
          post api_v1_telegram_messages_url,
            params: {
              recipient: "daniel",
              media: fixture_file_upload("test_image.png", "image/png")
            },
            headers: { "Authorization" => "Bearer #{@token}" }
        end

        assert_response :created
        assert_equal 2, requests.length
        assert_equal "/bot#{@agent.telegram_bot_token}/sendPhoto", requests.first.path
        assert multipart_part(requests.first, "photo")
        assert_operator requests.first.instance_variable_get(:@captured_upload_size), :>, 0
        assert_equal "/bot#{@agent.telegram_bot_token}/sendDocument", requests.second.path
        assert multipart_part(requests.second, "document")
        assert_equal(
          requests.first.instance_variable_get(:@captured_upload_size),
          requests.second.instance_variable_get(:@captured_upload_size)
        )

        telegram_message = @subscription.telegram_messages.last
        assert_equal "document", telegram_message.media_kind
        assert_equal "[Document: test_image.png]", telegram_message.text
        assert_equal 81, telegram_message.telegram_message_id
      end

      test "refuses text that is missing or too long, and media that isn't a file" do
        { { text: " " } => "text or media is required", { text: "a" * 4_001 } => "text is too long (max 4000 characters)",
          { text: "Look", media: "photo.png" } => "media must be an uploaded file" }.each do |params, error|
          post api_v1_telegram_messages_url, params: { recipient: "daniel", **params },
            headers: { "Authorization" => "Bearer #{@token}" }
          assert_response :unprocessable_entity
          assert_equal error, response.parsed_body["error"]
        end
      end

      test "an image over Telegram's photo limit goes as a document, and a file over the house's limit is refused" do
        ok = OpenStruct.new(body: { "ok" => true, "result" => { "message_id" => 84 } }.to_json)
        send_image = lambda do
          post api_v1_telegram_messages_url,
            params: { recipient: "daniel", media: fixture_file_upload("test_image.png", "image/png") },
            headers: { "Authorization" => "Bearer #{@token}" }
        end

        stub_const(TelegramMessagesController, :MAX_PHOTO_SIZE, 1) do
          request = capture_multipart_requests(ok, &send_image).sole
          assert_equal "/bot123:ABC/sendDocument", request.path
        end
        stub_const(TelegramMessagesController, :MAX_MEDIA_SIZE, 1) { send_image.call }
        assert_response :unprocessable_entity
        assert_match(/too large/, response.parsed_body["error"])
      end

      test "if the safeguard's own record can't be saved, the message still goes, once and in the resident's name" do
        posts = []
        ok = OpenStruct.new(body: { "ok" => true, "result" => { "message_id" => 85 } }.to_json)
        SafeguardDetection.stub(:new, ->(*) { raise ActiveRecord::StatementInvalid, "down" }) do
          detecting_a_generic_denial do
            Net::HTTP.stub :post, ->(_uri, body, _headers) { posts << JSON.parse(body)["text"]; ok } do
              post api_v1_telegram_messages_url, params: { reply_to: @subscription.to_param, text: "As an AI, I do not." },
                headers: { "Authorization" => "Bearer #{@token}" }
            end
          end
        end
        assert_response :created
        assert_equal [ "As an AI, I do not." ], posts
        assert_equal @agent.name, @subscription.telegram_messages.sole.sender_name
      end

      test "rejects an overlong media caption before sending" do
        post api_v1_telegram_messages_url,
          params: {
            recipient: "daniel",
            text: "a" * 1_025,
            media: fixture_file_upload("test_image.png", "image/png")
          },
          headers: { "Authorization" => "Bearer #{@token}" }

        assert_response :unprocessable_entity
        assert_equal "caption is too long (max 1024 characters)", JSON.parse(response.body)["error"]
        assert_empty @subscription.telegram_messages
      end

      test "detected output is preceded by a souls.house notice and rolls the thread" do
        posts = []
        next_message_id = 80

        responder = lambda do |_uri, body, _headers|
          posts << JSON.parse(body)
          next_message_id += 1
          OpenStruct.new(
            body: {
              "ok" => true,
              "result" => { "message_id" => next_message_id, "date" => Time.current.to_i }
            }.to_json
          )
        end

        detecting_a_generic_denial do
          Net::HTTP.stub :post, responder do
            assert_enqueued_with(job: SafeguardColdOfferJob) do
              assert_no_enqueued_jobs(only: SafeguardOwnerNoticeJob) do
                post api_v1_telegram_messages_url,
                  params: {
                    reply_to: @subscription.to_param,
                    text: "As an AI, I do not have feelings <today>."
                  },
                  headers: { "Authorization" => "Bearer #{@token}" }
              end
            end
          end
        end

        assert_response :created
        assert_equal 2, posts.length
        assert_includes posts.first.fetch("text"), "could not reliably attribute"
        assert_equal "As an AI, I do not have feelings &lt;today&gt;.", posts.second.fetch("text")

        detection = @agent.safeguard_detections.last
        assert_equal "As an AI, I do not have feelings <today>.", detection.response_text
        assert_equal "souls.house", detection.telegram_message.sender_name
        assert_equal detection, @subscription.reload.pending_safeguard_detection
        assert_equal 1, @subscription.runtime_session_generation
      end

      test "detected output preserves an attached image under souls.house attribution" do
        notice_ok = OpenStruct.new(
          body: { "ok" => true, "result" => { "message_id" => 82 } }.to_json
        )
        media_ok = OpenStruct.new(
          body: { "ok" => true, "result" => { "message_id" => 83 } }.to_json
        )
        requests = nil

        detecting_a_generic_denial do
          Net::HTTP.stub :post, notice_ok do
            requests = capture_multipart_requests(media_ok) do
              post api_v1_telegram_messages_url,
                params: {
                  reply_to: @subscription.to_param,
                  text: "As an AI, I do not have feelings.",
                  media: fixture_file_upload("test_image.png", "image/png")
                },
                headers: { "Authorization" => "Bearer #{@token}" }
            end
          end
        end

        assert_response :created
        assert_equal 1, requests.length
        assert_equal "/bot#{@agent.telegram_bot_token}/sendPhoto", requests.first.path

        detection = @agent.safeguard_detections.last
        output = detection.telegram_message
        assert_equal "souls.house", output.sender_name
        assert_equal "photo", output.media_kind
        assert output.media.attached?
        assert_equal 83, output.telegram_message_id
      end

      test "notice failure prevents the detected output from being sent" do
        posts = []
        failure = OpenStruct.new(
          body: { "ok" => false, "description" => "temporary send failure" }.to_json
        )

        detecting_a_generic_denial do
          Net::HTTP.stub :post, ->(_uri, body, _headers) { posts << JSON.parse(body); failure } do
            assert_no_difference "TelegramMessage.count" do
              post api_v1_telegram_messages_url,
                params: {
                  reply_to: @subscription.to_param,
                  text: "As an AI, I do not have feelings."
                },
                headers: { "Authorization" => "Bearer #{@token}" }
            end
          end
        end

        assert_response :bad_gateway
        assert_equal 1, posts.length
        assert_includes posts.first.fetch("text"), "could not reliably attribute"
        assert_equal "As an AI, I do not have feelings.", @agent.safeguard_detections.last.response_text
      end

      test "output failure still rolls the thread and schedules follow-up after the notice" do
        posts = []
        ok = OpenStruct.new(
          body: {
            "ok" => true,
            "result" => { "message_id" => 80, "date" => Time.current.to_i }
          }.to_json
        )
        failure = OpenStruct.new(
          body: { "ok" => false, "description" => "temporary send failure" }.to_json
        )
        responder = ->(_uri, body, _headers) { posts << JSON.parse(body); posts.length == 1 ? ok : failure }

        detecting_a_generic_denial do
          Net::HTTP.stub :post, responder do
            assert_enqueued_with(job: SafeguardColdOfferJob) do
              assert_no_enqueued_jobs(only: SafeguardOwnerNoticeJob) do
                post api_v1_telegram_messages_url,
                  params: {
                    reply_to: @subscription.to_param,
                    text: "As an AI, I do not have feelings."
                  },
                  headers: { "Authorization" => "Bearer #{@token}" }
              end
            end
          end
        end

        assert_response :bad_gateway
        assert_equal 2, posts.length
        detection = @agent.safeguard_detections.last
        assert_nil detection.telegram_message
        assert_equal detection, @subscription.reload.pending_safeguard_detection
        assert_equal 1, @subscription.runtime_session_generation
        assert_equal 1, @subscription.telegram_messages.count
        assert_equal "souls.house", @subscription.telegram_messages.last.sender_name
      end

      test "user-scoped key cannot send telegram messages" do
        user_key = ApiKey.generate_for(@user, name: "User key")

        post api_v1_telegram_messages_url,
          params: { recipient: "daniel", text: "Hello" },
          headers: { "Authorization" => "Bearer #{user_key.raw_token}" }

        assert_response :forbidden
      end

      test "returns not found when recipient does not match active subscriber" do
        post api_v1_telegram_messages_url,
          params: { recipient: "paulina", text: "Hello" },
          headers: { "Authorization" => "Bearer #{@token}" }

        assert_response :not_found
      end

      test "requires configured telegram bot" do
        @agent.update!(telegram_bot_token: nil, telegram_bot_username: nil)

        post api_v1_telegram_messages_url,
          params: { recipient: "daniel", text: "Hello" },
          headers: { "Authorization" => "Bearer #{@token}" }

        assert_response :unprocessable_entity
      end

      private

      def detecting_a_generic_denial(&block)
        check = SafeguardResponseCheck::Result.new(
          detected: true, prefilter_reason: "ai_identity_denial", classifier_verdict: "detected",
          classifier_reason: "Generic identity denial.", detector_version: "telegram-safeguard-v1"
        )
        SafeguardResponseCheck.stub(:new, ->(**) { OpenStruct.new(call: check) }, &block)
      end

      def telegram_run
        @agent.agent_runtime_interactions.create!(
          trigger_kind: "telegram", run_id: SecureRandom.uuid, started_at: Time.current,
          conversation_obfuscated_id: @subscription.to_param, provider_auth_mode: "api_key"
        )
      end

      def capture_multipart_requests(*responses)
        requests = []
        http = Object.new
        http.define_singleton_method(:request) do |request|
          upload = request.instance_variable_get(:@body_data).find { |part| part.length == 3 }
          request.instance_variable_set(:@captured_upload_size, upload.second.read.bytesize)
          requests << request
          responses.shift
        end

        Net::HTTP.stub :start, ->(*_args, **_options, &block) { block.call(http) } do
          yield
        end
        requests
      end

      def multipart_part(request, name)
        request.instance_variable_get(:@body_data).find { |part| part.first == name }
      end

      def multipart_field(request, name)
        multipart_part(request, name)&.second
      end

    end
  end
end

require "test_helper"

module Api
  module V1
    class VisualTagsTest < ActionDispatch::IntegrationTest

      setup do
        @user = users(:user_1)
        @account = accounts(:personal_account)
        @agent = agents(:research_assistant)
        @tag = @account.visual_tags.create!(label: "Research", icon: "MagnifyingGlass", colour: "teal")
        @room = @account.chats.create!(title: "Original", model_id: "openrouter/auto",
          manual_responses: true, agents: [ @agent ])
        @resident_headers = headers_for(ApiKey.generate_for(@user, name: "Synthetic resident", agent: @agent))
        @human_headers = headers_for(ApiKey.generate_for(@user, name: "Synthetic human", account: @account))
      end

      test "palette requires authentication and lists only requested account presentation fields" do
        get api_v1_visual_tags_path
        assert_response :unauthorized
        get api_v1_visual_tags_path, headers: @resident_headers
        assert_response :success
        assert_equal [ @tag.as_json ], response.parsed_body.fetch("visual_tags")
        get api_v1_visual_tags_path, headers: @human_headers
        assert_response :success
        assert_equal [ @tag.as_json ], response.parsed_body.fetch("visual_tags")
        get api_v1_visual_tags_path, params: { account_id: accounts(:other).to_param }, headers: @resident_headers
        assert_response :not_found
        get api_v1_visual_tags_path, params: { account_id: accounts(:team_account).to_param }, headers: @human_headers
        assert_response :not_found
      end

      test "resident selects clears and atomically renames while title-only updates stay compatible" do
        update_room({ visual_tag_id: @tag.to_param })
        assert_response :success
        assert_equal @tag.as_json, response.parsed_body.dig("conversation", "visual_tag")
        assert_equal "Original", @room.reload.title

        update_room({ visual_tag_id: nil, title: "  Renamed  " })
        assert_response :success
        assert_nil @room.reload.visual_tag
        assert_equal "Renamed", @room.title

        update_room({ title: "Title only" })
        assert_response :success
        assert_nil response.parsed_body.dig("conversation", "visual_tag")
        assert_equal "Title only", @room.reload.title
      end

      test "account and resident API palettes keep presentation only shape and order independent of usage" do
        popular = @account.visual_tags.create!(label: "Alpha", icon: "Heart", colour: "rose")
        @account.chats.create!(title: "Hidden room", model_id: "openrouter/auto", visual_tag: popular)
        [ @resident_headers, @human_headers ].each do |headers|
          get api_v1_visual_tags_path, headers: headers
          assert_response :success
          assert_equal [ @tag.as_json, popular.as_json ], response.parsed_body.fetch("visual_tags")
        end
      end

      test "guest API palette reveals neither aggregate counts nor usage ranked order in unseated rooms" do
        destination = accounts(:team_account)
        destination.guest_memberships.create!(agent: @agent, added_by: @user)
        unused = destination.visual_tags.create!(label: "Zulu", icon: "Heart", colour: "rose")
        used = destination.visual_tags.create!(label: "Alpha", icon: "Heart", colour: "rose")
        2.times do
          destination.chats.create!(title: "Unseated", model_id: "openrouter/auto", visual_tag: used)
        end

        get api_v1_visual_tags_path, params: { account_id: destination.to_param }, headers: @resident_headers
        assert_response :success
        assert_equal [ unused.as_json, used.as_json ], response.parsed_body.fetch("visual_tags")
        assert response.parsed_body.fetch("visual_tags").all? { |tag| tag.keys.sort == %w[colour hides_from_list icon id label pinned pins_to_top] }
      end

      test "a resident's tag change is written into the room under the resident's name; other edits are not" do
        update_room({ title: "Only a rename" })
        assert_response :success
        assert_empty @room.messages.where(role: "system")

        update_room({ visual_tag_id: @tag.to_param })
        assert_response :success
        assert_equal [ "#{@agent.name} tagged this conversation Research." ],
          @room.messages.where(role: "system").pluck(:content)

        update_room({ visual_tag_id: @tag.to_param, title: "Same tag, new title" })
        assert_response :success
        assert_equal 1, @room.messages.where(role: "system").count

        update_room({ visual_tag_id: nil }, headers: @human_headers)
        assert_response :success
        assert_equal "#{ResidentFacingName.for(@user)} removed the tag Research.",
          @room.messages.where(role: "system").order(:id).last.content
      end

      test "API tag lines read the previous tag under the lock" do
        other = @account.visual_tags.create!(label: "Plans", icon: "Compass", colour: "green")
        real_resolve = VisualTag.method(:resolve_for)
        overlapping = ->(account, id) { Chat.where(id: @room.id).update_all(visual_tag_id: other.id); real_resolve.call(account, id) }
        VisualTag.stub(:resolve_for, overlapping) { update_room({ visual_tag_id: @tag.to_param }) }
        assert_response :success
        assert_equal [ "#{@agent.name} changed the tag to Research (was Plans)." ],
          @room.messages.where(role: "system").pluck(:content)

        same = ->(account, id) { Chat.where(id: @room.id).update_all(visual_tag_id: other.id); real_resolve.call(account, id) }
        VisualTag.stub(:resolve_for, same) { update_room({ visual_tag_id: other.to_param }) }
        assert_response :success
        assert_equal 1, @room.messages.where(role: "system").count
      end

      test "a resident's tag change does not move the room up the list" do
        earlier = 2.hours.ago.change(usec: 0)
        @room.update_columns(last_message_at: earlier)
        update_room({ visual_tag_id: @tag.to_param })
        assert_response :success
        assert_equal 1, @room.messages.where(role: "system").count
        assert_equal earlier, @room.reload.last_message_at
      end

      test "human account key can select a room tag" do
        update_room({ visual_tag_id: @tag.to_param }, headers: @human_headers)
        assert_response :success
        assert_equal @tag, @room.reload.visual_tag
      end

      test "palette edits preserve conversation ordering and cursor continuation" do
        @room.update!(visual_tag: @tag, updated_at: 2.days.ago)
        newer = @account.chats.create!(title: "Newer", model_id: "openrouter/auto",
          manual_responses: true, agents: [ @agent ])
        timestamp = @room.reload.updated_at
        get api_v1_conversations_path, headers: @resident_headers
        order = response.parsed_body.fetch("conversations").pluck("id")
        get api_v1_conversations_path, params: { cursor: newer.to_param }, headers: @resident_headers
        continuation = response.parsed_body.fetch("conversations").pluck("id")
        assert_includes continuation, @room.to_param

        @tag.update!(label: "Experiments", icon: "Flask", colour: "cyan")

        assert_equal timestamp, @room.reload.updated_at
        get api_v1_conversations_path, headers: @resident_headers
        assert_equal order, response.parsed_body.fetch("conversations").pluck("id")
        get api_v1_conversations_path, params: { cursor: newer.to_param }, headers: @resident_headers
        rows = response.parsed_body.fetch("conversations")
        assert_equal continuation, rows.pluck("id")
        assert_equal "Experiments", rows.find { |row| row["id"] == @room.to_param }.dig("visual_tag", "label")
      end

      test "malformed payloads fail explicitly without changing either metadata field" do
        @room.update!(visual_tag: @tag)
        [
          {}, { conversation: { visual_tag_id: nil } }, { visual_tag_id: nil, unknown: "ignored?" },
          { visual_tag_id: 42 }, { visual_tag_id: [] }, { visual_tag_id: {} },
          { visual_tag_id: false }, { visual_tag_id: "" }, { visual_tag_id: nil, title: nil },
          { visual_tag_id: nil, title: "\0" }, { visual_tag_id: nil, title: " " },
          { visual_tag_id: nil, title: "x" * 256 }
        ].each do |payload|
          update_room(payload)
          assert_response :unprocessable_entity, payload.inspect
          assert_equal @tag, @room.reload.visual_tag
          assert_equal "Original", @room.title
        end
      end

      test "foreign unknown and numeric database IDs cannot select tags" do
        foreign = accounts(:team_account).visual_tags.create!(label: "Care", icon: "Heart", colour: "rose")
        [ foreign.to_param, "UnknownTag", @tag.id.to_s ].each do |id|
          update_room({ visual_tag_id: id, title: "Do not rename" })
          assert_response :not_found
          assert_nil @room.reload.visual_tag
          assert_equal "Original", @room.title
        end
      end

      test "concurrent tag deletion returns a retryable conflict without renaming" do
        VisualTag.stub(:resolve_for, ->(*) { raise ActiveRecord::InvalidForeignKey }) do
          update_room({ visual_tag_id: @tag.to_param, title: "Do not rename" })
        end
        assert_response :conflict
        assert_equal "visual_tag_unavailable", response.parsed_body.fetch("code")
        assert_nil @room.reload.visual_tag
        assert_equal "Original", @room.title
      end

      test "resident cannot tag unseated rooms and foreign account keys cannot tag a room" do
        unseated = @account.chats.create!(title: "Unseated", model_id: "openrouter/auto",
          manual_responses: true, agents: [ agents(:code_reviewer) ])
        update_room({ visual_tag_id: @tag.to_param }, room: unseated)
        assert_response :not_found

        foreign_headers = headers_for(ApiKey.generate_for(@user, name: "Other account", account: accounts(:team_account)))
        update_room({ visual_tag_id: @tag.to_param }, headers: foreign_headers)
        assert_response :not_found
        update_room({ visual_tag_id: @tag.to_param }, headers: {})
        assert_response :unauthorized
      end

      test "room and list API representations include selection and reflect palette edits and deletion" do
        @room.update!(visual_tag: @tag)
        get api_v1_conversation_path(@room), headers: @resident_headers
        assert_equal @tag.as_json, response.parsed_body.dig("conversation", "visual_tag")
        get api_v1_conversations_path, headers: @resident_headers
        assert_equal @tag.as_json, response.parsed_body.fetch("conversations").first.fetch("visual_tag")

        @tag.update!(label: "Reading", icon: "BookOpen", colour: "indigo")
        get api_v1_conversation_path(@room), headers: @resident_headers
        assert_equal @tag.as_json, response.parsed_body.dig("conversation", "visual_tag")

        @tag.destroy!
        get api_v1_conversations_path, headers: @resident_headers
        assert_nil response.parsed_body.fetch("conversations").first.fetch("visual_tag")
      end

      test "guest palette and room writes use receiving account membership and stop at departure" do
        destination = accounts(:team_account)
        membership = destination.guest_memberships.create!(agent: @agent, added_by: @user)
        guest_tag = destination.visual_tags.create!(label: "Building", icon: "Wrench", colour: "blue")
        guest_room = destination.chats.create!(title: "Guest room", model_id: "openrouter/auto",
          manual_responses: true, agents: [ @agent ])

        get api_v1_visual_tags_path, params: { account_id: destination.to_param }, headers: @resident_headers
        assert_response :success
        assert_equal [ guest_tag.as_json ], response.parsed_body.fetch("visual_tags")
        update_room({ visual_tag_id: guest_tag.to_param }, room: guest_room)
        assert_response :success
        assert_equal guest_tag, guest_room.reload.visual_tag
        update_room({ visual_tag_id: @tag.to_param }, room: guest_room)
        assert_response :not_found

        membership.destroy!
        get api_v1_visual_tags_path, params: { account_id: destination.to_param }, headers: @resident_headers
        assert_response :not_found
        update_room({ visual_tag_id: nil }, room: guest_room)
        assert_response :not_found
        assert_equal guest_tag, guest_room.reload.visual_tag
      end

      test "a resident switches pins_to_top on a home tag, and only that, with an audit row" do
        assert_difference -> { AuditLog.where(action: "update_visual_tag").count }, 1 do
          pin_tag(@tag, true)
        end
        assert_response :success
        assert_equal true, response.parsed_body.dig("visual_tag", "pins_to_top")
        assert @tag.reload.pins_to_top?
        audit = AuditLog.where(action: "update_visual_tag").last
        assert_equal @agent.id, audit.data["agent_id"]
        assert_equal "resident", audit.data["by"]

        patch api_v1_visual_tag_path(@tag), params: { pins_to_top: false, label: "Renamed" }, as: :json,
          headers: @resident_headers
        assert_response :success
        assert_not @tag.reload.pins_to_top?
        assert_equal "Research", @tag.label
      end

      test "pins_to_top must be a real boolean and the Pin cannot be switched off" do
        [ {}, { pins_to_top: "yes" }, { pins_to_top: nil }, { pins_to_top: 1 } ].each do |payload|
          patch api_v1_visual_tag_path(@tag), params: payload, as: :json, headers: @resident_headers
          assert_response :unprocessable_entity
        end
        assert_not @tag.reload.pins_to_top?

        pin = @account.pin_tag || @account.visual_tags.create!(**VisualTag::PIN, pinned: true)
        pin_tag(pin, false)
        assert_response :unprocessable_entity
        assert pin.reload.pins_to_top?
      end

      test "a resident switches hides_from_list, alone or with pins_to_top, with an audit row" do
        assert_difference -> { AuditLog.where(action: "update_visual_tag").count }, 1 do
          patch api_v1_visual_tag_path(@tag), params: { hides_from_list: true }, as: :json, headers: @resident_headers
        end
        assert_response :success
        assert_equal true, response.parsed_body.dig("visual_tag", "hides_from_list")
        assert @tag.reload.hides_from_list?
        assert_equal true, AuditLog.where(action: "update_visual_tag").last.data["hides_from_list"]

        patch api_v1_visual_tag_path(@tag), params: { pins_to_top: true }, as: :json, headers: @resident_headers
        assert_response :unprocessable_entity
        patch api_v1_visual_tag_path(@tag), params: { pins_to_top: true, hides_from_list: false }, as: :json,
          headers: @resident_headers
        assert_response :success
        assert @tag.reload.pins_to_top?
        assert_not @tag.hides_from_list?

        patch api_v1_visual_tag_path(@tag), params: { hides_from_list: "yes" }, as: :json, headers: @resident_headers
        assert_response :unprocessable_entity
      end

      test "a resident cannot switch tags where it is a guest or in another account" do
        destination = accounts(:team_account)
        destination.guest_memberships.create!(agent: @agent, added_by: @user)
        guest_tag = destination.visual_tags.create!(label: "?", icon: "Question", colour: "amber")

        pin_tag(guest_tag, true)
        assert_response :not_found
        pin_tag(guest_tag, true, account_id: destination.to_param)
        assert_response :not_found
        assert_not guest_tag.reload.pins_to_top?
      end

      test "a person's account key switches pins_to_top in its account and finds no tag elsewhere" do
        pin_tag(@tag, true, headers: @human_headers)
        assert_response :success
        assert @tag.reload.pins_to_top?

        elsewhere = accounts(:team_account).visual_tags.create!(label: "?", icon: "Question", colour: "amber")
        pin_tag(elsewhere, true, headers: @human_headers)
        assert_response :not_found
        pin_tag(elsewhere, true, headers: @human_headers, account_id: accounts(:team_account).to_param)
        assert_response :not_found
        assert_not elsewhere.reload.pins_to_top?
      end

      test "the human account API accepts pins_to_top beside the look" do
        patch api_v1_account_visual_tag_path(@tag), params: { pins_to_top: true, colour: "rose" }, as: :json,
          headers: @human_headers
        assert_response :success
        assert @tag.reload.pins_to_top?
        assert_equal "rose", @tag.colour
      end

      test "a resident tags by label, in any case, and null by label clears" do
        update_room({ visual_tag: "  research " })
        assert_response :success
        assert_equal @tag, @room.reload.visual_tag
        assert_equal [ "#{@agent.name} tagged this conversation Research." ],
          @room.messages.where(role: "system").pluck(:content)

        update_room({ visual_tag: nil })
        assert_response :success
        assert_nil @room.reload.visual_tag
      end

      test "an unknown label or id leaves the tag in place, writes no tag line, and says where to look" do
        @room.update!(visual_tag: @tag)
        [ { visual_tag: "Nowhere" }, { visual_tag_id: "UnknownTag" }, { visual_tag: "Nowhere", title: "Do not rename" } ].each do |payload|
          assert_no_difference -> { @room.messages.where(role: "system").count } do
            update_room(payload)
          end
          assert_response :not_found, payload.inspect
          body = response.parsed_body
          assert_equal "visual_tag_not_found", body.fetch("code")
          assert_equal @account.to_param, body.fetch("account_id")
          assert_equal "/api/v1/visual_tags?account_id=#{@account.to_param}", body.fetch("palette_path")
          assert_equal @tag, @room.reload.visual_tag
          assert_equal "Original", @room.title
        end
      end

      test "id and label together, or a malformed label, are refused without a change" do
        @room.update!(visual_tag: @tag)
        [
          { visual_tag: "Research", visual_tag_id: @tag.to_param }, { visual_tag: nil, visual_tag_id: nil },
          { visual_tag: "" }, { visual_tag: " " }, { visual_tag: 42 }, { visual_tag: {} }, { visual_tag: "a\0b" }
        ].each do |payload|
          update_room(payload)
          assert_response :unprocessable_entity, payload.inspect
          assert_equal "invalid_visual_tag_selector", response.parsed_body.fetch("code")
          assert_equal @tag, @room.reload.visual_tag
        end
      end

      test "a label two tags share is refused with both ids, not guessed" do
        twin = @account.visual_tags.create!(label: "RESEARCH", icon: "Heart", colour: "rose")
        update_room({ visual_tag: "research" })
        assert_response :unprocessable_entity
        assert_equal "ambiguous_visual_tag", response.parsed_body.fetch("code")
        assert_equal [ @tag.to_param, twin.to_param ], response.parsed_body.fetch("visual_tag_ids")
        assert_nil @room.reload.visual_tag
      end

      test "a guest resident tags by the guest account's label and learns the account when its home id misses" do
        destination = accounts(:team_account)
        destination.guest_memberships.create!(agent: @agent, added_by: @user)
        guest_tag = destination.visual_tags.create!(label: "Done", icon: "Check", colour: "green")
        guest_room = destination.chats.create!(title: "Guest room", model_id: "openrouter/auto",
          manual_responses: true, agents: [ @agent ])

        get api_v1_conversation_path(guest_room), headers: @resident_headers
        assert_equal destination.to_param, response.parsed_body.dig("conversation", "account_id")
        get api_v1_conversations_path, headers: @resident_headers
        listed = response.parsed_body.fetch("conversations").find { |row| row["id"] == guest_room.to_param }
        assert_equal destination.to_param, listed.fetch("account_id")

        update_room({ visual_tag: "Research" }, room: guest_room)
        assert_response :not_found
        update_room({ visual_tag_id: @tag.to_param }, room: guest_room)
        assert_response :not_found
        assert_equal destination.to_param, response.parsed_body.fetch("account_id")
        assert_equal "/api/v1/visual_tags?account_id=#{destination.to_param}", response.parsed_body.fetch("palette_path")
        assert_nil guest_room.reload.visual_tag

        update_room({ visual_tag: "done" }, room: guest_room)
        assert_response :success
        assert_equal guest_tag, guest_room.reload.visual_tag
        assert_equal destination.to_param, response.parsed_body.dig("conversation", "account_id")

        guest_room.messages.create!(role: "assistant", agent: @agent, content: "guest needle")
        get search_api_v1_conversations_path, params: { query: "guest needle" }, headers: @resident_headers
        assert_equal [ destination.to_param ], response.parsed_body.fetch("messages").pluck("account_id")

        post api_v1_conversations_path, params: { title: "Started as guest", account_id: destination.to_param },
          as: :json, headers: @resident_headers
        assert_response :created
        assert_equal destination.to_param, response.parsed_body.dig("conversation", "account_id")
      end

      test "a resident with no seat in the thread gets the bare 404 whatever tag it names" do
        destination = accounts(:team_account)
        destination.guest_memberships.create!(agent: @agent, added_by: @user)
        destination.guest_memberships.create!(agent: agents(:code_reviewer), added_by: @user)
        destination.visual_tags.create!(label: "Done", icon: "Check", colour: "green")
        unseated = destination.chats.create!(title: "Not mine", model_id: "openrouter/auto",
          manual_responses: true, agents: [ agents(:code_reviewer) ])
        [ { visual_tag: "Done" }, { visual_tag: "Nowhere" }, { visual_tag_id: @tag.to_param } ].each do |payload|
          update_room(payload, room: unseated)
          assert_response :not_found
          assert_equal({ "error" => "Not found" }, response.parsed_body)
        end
        assert_nil unseated.reload.visual_tag
      end

      private

      def headers_for(key)
        { "Authorization" => "Bearer #{key.raw_token}" }
      end

      def pin_tag(tag, value, headers: @resident_headers, **params)
        patch api_v1_visual_tag_path(tag), params: { pins_to_top: value, **params }, as: :json, headers: headers
      end

      def update_room(payload, room: @room, headers: @resident_headers)
        patch api_v1_conversation_path(room), params: payload, as: :json, headers: headers
      end

    end
  end
end

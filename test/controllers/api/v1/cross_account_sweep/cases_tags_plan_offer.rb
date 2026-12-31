# The visual tag switches, a whiteboard's tags, and a resident's own answer to
# the plan offer. Visual tags and whiteboard tags are found inside the caller's
# own account (a resident's home; a person's through human_account! or
# find_human_record!), so another account's id is 404. The plan offer is the
# calling resident's own (sweep_self).
module ApiV1CrossAccountSweep

  %w[PATCH PUT].each do |verb|
    sweep "#{verb} /api/v1/visual_tags/:id" do |side, _kind|
      tag = side.account.visual_tags.create!(label: "Sweep switch #{SecureRandom.hex(3)}", icon: "Check", colour: "teal")
      { path: "/api/v1/visual_tags/#{tag.to_param}", params: in_account(side, pins_to_top: true),
        effect: -> { tag.reload.pins_to_top? } }
    end

    sweep "#{verb} /api/v1/whiteboards/:whiteboard_id/tags" do |side, _kind|
      residents_on!
      whiteboard = side.account.whiteboards.create!(name: "Sweep tags", content: "Notes")
      { path: "/api/v1/whiteboards/#{whiteboard.to_param}/tags", params: { add: [ "swept" ] },
        effect: -> { whiteboard.reload.tag_names.include?("swept") } }
    end
  end

  sweep_self "GET /api/v1/plan_offer", **RESIDENT_SELF do |side|
    answer = side.name == "a" ? "off" : "on"
    side.resident.answer_plan_offer!(answer)
    { path: "/api/v1/plan_offer", seen: answer, read: ->(body) { body.dig("plan_offer", "answer") } }
  end

  %w[PATCH PUT].each do |verb|
    sweep_self "#{verb} /api/v1/plan_offer", **RESIDENT_SELF do |side|
      agent = side.resident
      agent.answer_plan_offer!("on")
      { path: "/api/v1/plan_offer", params: { answer: "off" },
        state: -> { agent.reload.plan_offer_answer }, effect: -> { agent.reload.plan_offer_answer == "off" } }
    end
  end

  sweep_self "GET /api/v1/quiet_wake", **RESIDENT_SELF do |side|
    side.resident.answer_quiet_wake!(side.name == "a" ? "off" : "on")
    { path: "/api/v1/quiet_wake", seen: side.name != "a", read: ->(body) { body.dig("quiet_wake", "on") } }
  end

  %w[PATCH PUT].each do |verb|
    sweep_self "#{verb} /api/v1/quiet_wake", **RESIDENT_SELF do |side|
      agent = side.resident
      agent.answer_quiet_wake!("on")
      { path: "/api/v1/quiet_wake", params: { answer: "off" },
        state: -> { agent.reload.quiet_wake_on? }, effect: -> { !agent.reload.quiet_wake_on? } }
    end
  end

end

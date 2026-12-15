# Executed inside the current web container by the host worker (#1352).
# Prints the runtime images the house still names, so the image trim never
# removes one: every resident's container_image tag (host or VM, running or
# not), and for each VM placement the image IDs its runner last confirmed
# starting. A VM runs an image built on this host and handed over by ID, and
# the next roll inspects that ID here (worker.roll_runtime), so it must stay.
# Health, reachability and placement state are deliberately ignored: an
# unreachable VM still owns its image. stdout is private to the host worker.
require "json"

image_id = Agents::RemoteRuntime::IMAGE_ID
tags = Agent.where.not(container_image: [ nil, "" ]).distinct.pluck(:container_image)
ids = []
AgentPlacement.where(backend: "hetzner_cloud").find_each do |placement|
  RunnerEnrollment.where(agent_placement_id: placement.id).find_each do |enrollment|
    enrollment.commands.where(kind: "start_resident", state: "done").where.not(finished_at: nil)
      .order(finished_at: :desc, id: :desc).limit(2).each do |command|
      image = command.result.to_h.dig("result", "image").to_s
      ids << image if image_id.match?(image)
    end
  end
end
puts({ tags: tags.sort, image_ids: ids.uniq.sort }.to_json)

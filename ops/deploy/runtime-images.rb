# Executed inside the current web container by the host worker (#1352).
# Prints the runtime images the house still names, so the image trim never
# removes one: every resident's container_image tag (host or VM, running or
# not), and for every runner enrollment (any backend, any health) the image
# IDs it was sent and has not finished with (queued or delivered
# start_resident / check_runtime_trust: it may still fetch them) and the last
# two it confirmed starting. A VM runs an image built on this host and handed
# over by ID, and the next roll inspects that ID here (worker.roll_runtime),
# so it must stay. Health, reachability and placement state are deliberately
# ignored: an unreachable VM still owns its image. stdout is private to the
# host worker.
require "json"

image_id = Agents::RemoteRuntime::IMAGE_ID
tags = Agent.where.not(container_image: [ nil, "" ]).distinct.pluck(:container_image)
ids = []
RunnerEnrollment.find_each do |enrollment|
  enrollment.commands.where(kind: RunnerEnrollment::IMAGE_FETCH_KINDS, state: %w[queued delivered]).each do |command|
    # An unreadable payload or a missing ID makes the whole answer unknown
    # (the worker then keeps every image), never a shorter list. The error
    # names nothing from the payload.
    image = begin
      JSON.parse(command.payload_json.to_s)["image"]
    rescue StandardError
      nil
    end
    raise "Unreadable outstanding runner command" unless image.is_a?(String) && image_id.match?(image)
    ids << image
  end
  enrollment.commands.where(kind: "start_resident", state: "done").where.not(finished_at: nil)
    .order(finished_at: :desc, id: :desc).limit(2).each do |command|
    image = command.result.to_h.dig("result", "image").to_s
    ids << image if image_id.match?(image)
  end
end
puts({ tags: tags.sort, image_ids: ids.uniq.sort }.to_json)

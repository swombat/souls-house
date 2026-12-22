require "test_helper"
require "erb"
require "yaml"

class ResidentTurnQueueConfigurationTest < ActiveSupport::TestCase

  test "every recurring task lands on a queue some worker serves" do
    served = queue_workers.flat_map { |worker| Array(worker["queues"]) }
    tasks = YAML.load_file(Rails.root.join("config/recurring.yml"), aliases: true).fetch("production")
    unserved = tasks.filter_map do |key, options|
      job_class = options["class"] ? options["class"].constantize : SolidQueue::RecurringTask.default_job_class
      queue = options["queue"] || job_class.new.queue_name
      "#{key} (#{queue})" unless served.include?(queue)
    end
    assert_empty unserved
  end

  test "ordinary work retains a pool that cannot consume resident polling jobs" do
    workers = queue_workers
    ordinary = workers.find { |worker| Array(worker["queues"]).include?("default") }
    resident = workers.find { |worker| Array(worker["queues"]).include?("resident_dispatch") }
    assert ordinary
    assert resident
    assert_not_includes Array(ordinary["queues"]), "*"
    assert_not_includes Array(ordinary["queues"]), "resident_dispatch"
    assert_operator ordinary["threads"], :>, 0
    assert_operator resident["threads"], :>, 0
  end

  private

  def queue_workers
    YAML.safe_load(ERB.new(Rails.root.join("config/queue.yml").read).result, aliases: true)
      .fetch("production").fetch("workers")
  end

end

# frozen_string_literal: true

require_relative "test_helper"
require "open3"
require "rbconfig"
require "tmpdir"

class WatcherTest < Minitest::Test
  # A regression crashes the interpreter, so the watchers live in a child process.
  def test_watchers_dropped_without_close_leave_the_process_running
    skip "the Windows watcher still needs an explicit close" if Gem.win_platform?
    script = <<~RUBY
      require "zaniah"
      directory = File.realpath(ARGV.fetch(0))
      drop = -> { Zaniah::Platform.watch([directory], latency: 0).poll; nil }
      5.times { drop.call }
      5.times { GC.start; Array.new(20_000) { "x" * 50 } }
      live = Zaniah::Platform.watch([directory], latency: 0)
      events = []
      200.times do |index|
        File.binwrite(File.join(directory, "file\#{index}"), "x")
        events.concat(live.poll(timeout: 0.05))
        break unless events.empty?
      end
      classes = [live.class]
      live.close
      abort "no events" if events.empty?
      live = nil
      GC.start
      print ObjectSpace.each_object(classes.first).count < 5 ? "collected" : "retained"
    RUBY
    Dir.mktmpdir do |directory|
      output, status = Open3.capture2e(RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-e", script, directory)
      assert_predicate status, :success?, output[0, 400]
      assert_equal "collected", output.lines.last
    end
  end
end

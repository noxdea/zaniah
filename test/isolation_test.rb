# frozen_string_literal: true

require_relative "test_helper"
require "open3"
require "rbconfig"

class IsolationTest < Minitest::Test
  def test_built_gem_runs_with_declared_dependencies
    root = File.expand_path("..", __dir__)
    refute Dir[File.join(root, "lib/**/*.rb")].any? { |path| File.read(path).match?(/\bCanopus\b/) }, "UI must not reference its editor consumer"
    output, status = Open3.capture2e(RbConfig.ruby, File.join(root, "tools/check_dependencies.rb"),
      File.join(__dir__, "type/smoke.rb"), chdir: root)
    assert status.success?, output
    assert_equal 1, output.scan("public API smoke:").length
    assert_includes output, "runtime dependencies: alhena, rexml, unicode-display_width"
  end

  def test_missing_fiddle_is_explained
    script = <<~RUBY
      require "zaniah"
      module WithoutFiddle
        def require(name)
          return super unless name.start_with?("fiddle")
          raise LoadError.new("cannot load such file -- \#{name}").tap { |error| error.define_singleton_method(:path) { name } }
        end
      end
      Object.prepend(WithoutFiddle)
      [-> { Zaniah::Platform.watch(["."]) }, -> { Zaniah::Platform.displays(backend: :linux) },
        -> { Zaniah::Platform.open_window(backend: :windows) }, -> { Zaniah::GPU.create(backend: :vulkan) }].each do |call|
        call.call
        abort "loaded without fiddle"
      rescue LoadError => error
        abort error.message unless error.message.include?('add `gem "fiddle"` to your Gemfile')
      end
    RUBY
    output, status = Open3.capture2e(RbConfig.ruby, "-I", File.expand_path("../lib", __dir__), "-e", script)
    assert status.success?, output
  end
end

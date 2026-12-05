# frozen_string_literal: true

require "bundler/gem_tasks"
require "rake/clean"

CLEAN.include("ext/rhoella_native/target")

# The cross-gem native:<platform> tasks (rb-sys extension task).
Dir.glob("rakelib/*.rake").each { |rake| load rake }

# Native gem building (the parsanol-ruby pattern): the source gem
# compiles the extension on install; the cross-gem build produces the
# platform gems.
namespace :gem do
  desc "Build the source gem (compiles the extension on install)"
  task "native:any" do
    sh "rake gem:platform:any gem"
  end

  desc "Define the gem task to build on any platform (compile on install)"
  task "platform:any" do
    spec = Gem::Specification.load("rhoella.gemspec").dup
    Gem::PackageTask.new(spec).define
  end
end

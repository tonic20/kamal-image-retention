# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "kamal_image_retention"

class ImageRetentionTest < Minitest::Test
  def test_release_alias_must_match_the_obsolete_build
    host = Object.new
    calls = []
    host.define_singleton_method(:docker) do |*args|
      calls << args
      args[1] == "inspect" ? "old" : "old new"
    end
    host.define_singleton_method(:inspect_rows) do |*|
      [ %Q(old 2026-01-01T00:00:00Z ["reg/app:#{"a" * 40}","app:release-aaaaaaa","app:release-ccccccc","other:release-aaaaaaa"]),
        %Q(new 2026-02-01T00:00:00Z ["reg/app:#{"b" * 40}","app:release-bbbbbbb"]) ]
    end
    assert_equal 1, KamalImageRetention::Releases.clean_build(host, "reg/app", 1, Set["app:release-aaaaaaa"], false, release_alias: "app")
    assert_equal 2, KamalImageRetention::Releases.clean_build(host, "reg/app", 1, Set.new, true, release_alias: "app")
    assert_equal ["reg/app:#{"a" * 40}", "app:release-aaaaaaa"], calls.select { |args| args[1] == "rm" }.map(&:last)
  end

  def test_build_only_applies_local_policy_and_never_mutates_registry
    registry = Struct.new(:server, :local?).new("localhost:5555", true)
    config = Struct.new(:registry, :app_hosts, :all_hosts, :ssh, :run_directory, :repository, :image,
      :retain_containers, :service).new(registry, ["host"], ["host"], nil, ".kamal", "localhost:5555/app", "app", 5, "app")
    host = Object.new
    host.define_singleton_method(:open) { |&block| block.call(self) }
    host.define_singleton_method(:inventory) { |_| Set.new }
    retention = Object.new
    calls = []
    retention.define_singleton_method(:clean) { |_, n, _, apply, _| calls << [:registry, n, apply]; {} }
    retention.define_singleton_method(:copies) { {} }
    build = lambda { |_, _, n, _, apply, **| calls << [:local, n, apply]; 0 }
    Kamal::Configuration.stub(:create_from, config) do
      KamalImageRetention::DockerHost.stub(:new, host) do
        KamalImageRetention::RegistryRetention.stub(:new, retention) do
          KamalImageRetention::Releases.stub(:clean_build, build) do
            Dir.mktmpdir do |home|
              Dir.stub(:home, home) do
                capture_io { KamalImageRetention::CLI.run(%w[--keep-local 2 --apply --build-only]) }
              end
            end
          end
        end
      end
    end
    assert_equal [[:registry, 5, false], [:local, 2, true]], calls
  end

  def test_temporary_builds_age_out_only_when_enabled_without_displacing_commits
    dirty = "#{"a" * 40}_uncommitted_"
    tags = { dirty + "0" * 16 => 1, "b" * 40 => 2, "c" * 40 => 3,
      dirty + "1" * 16 => 4, dirty + "custom" => 5, "stable" => 6, dirty + "2" * 16 => 0 }
    used = Set[0]
    assert_equal tags.values.to_set, KamalImageRetention::Releases.protected_tags(tags, 2, used, "repo") { |id| id }
    keep = KamalImageRetention::Releases.protected_tags(tags, 2, used, "repo", include_uncommitted: true) { |id| id }
    assert_equal Set[0, 2, 3, 4, 5, 6], keep
  end

  def test_local_pruning_requires_a_matching_registry_copy_for_remote_containers
    host = Object.new
    tags = (1..8).map { |i| "%040x" % i }
    refs = tags.map { |tag| "reg/app:#{tag}" }
    calls = []
    host.define_singleton_method(:inspect_rows) do |*|
      refs.each_with_index.map { |ref, i| %Q(id#{i} 2026-01-0#{i + 1}T00:00:00Z ["#{ref}"]) }
    end
    host.define_singleton_method(:docker) do |*args|
      calls << args
      args.last == refs[5] ? "retagged" : "id#{refs.index(args.last)}"
    end
    local = Set["id0", refs[1]]
    remote = Set["id2", refs[3], "id4"]
    copies = tags.each_with_index.to_h { |tag, i| [tag, Set["id#{i}"]] }
    copies.delete(tags[2])
    copies[tags[3]] = Set["different"]
    clean = lambda do |apply, backed|
      KamalImageRetention::Releases.clean_build(host, "reg/app", 2, local, apply, remote: remote, copies: backed)
    end
    assert_equal 1, clean.call(false, {})
    assert_equal 2, clean.call(false, copies)
    assert_empty calls.select { |args| args[1] == "rm" }
    clean.call(true, copies)
    assert_equal [["image", "rm", refs[4]]], calls.select { |args| args[1] == "rm" }
  end

  def test_build_keeps_named_and_in_use_images_and_counts_distinct_builds
    tags = (1..8).to_h { |i| [ "%040x" % i, i ] }
    tags["f" * 40] = 8
    tags["stable"] = 1
    used = Set["registry/app:%040x" % 2, 3]
    keep = KamalImageRetention::Releases.protected_tags(tags, 3, used, "registry/app") { |id| id }
    assert_equal Set[1, 2, 3, 6, 7, 8], keep
  end

  def test_build_only_removes_tags_from_the_selected_repository
    docker = Object.new
    calls = []
    docker.define_singleton_method(:docker) do |*args|
      calls << args
      args[1] == "inspect" ? "old" : "old new"
    end
    docker.define_singleton_method(:inspect_rows) do |*|
      [ %Q(old 2026-01-01T00:00:00Z ["reg/app:#{"a" * 40}","reg/other:#{"a" * 40}"]),
        %Q(new 2026-02-01T00:00:00Z ["reg/app:#{"b" * 40}"]) ]
    end
    assert_equal 1, KamalImageRetention::Releases.clean_build(docker, "reg/app", 1, Set.new, true)
    assert_equal [ [ "image", "rm", "reg/app:#{"a" * 40}" ] ], calls.select { |args| args[1] == "rm" }
  end

  def test_registry_protects_container_platforms_and_digest_only_indexes
    tags = (1..8).to_h { |i| [ "%040x" % i, "release#{i}" ] }
    manifests = tags.values.to_h { |id| [ id, { "config" => { "digest" => "cfg#{id.delete_prefix("release")}" } } ] }
    manifests["release2"] = { "manifests" => [ { "digest" => "platform" } ] }
    manifests["platform"] = { "config" => { "digest" => "cfg2" } }
    manifests["untagged"] = { "manifests" => [ { "digest" => "release3" } ] }
    api = Object.new
    api.define_singleton_method(:content) do |path, id|
      if path.include?("/blobs/")
        { created: "2026-01-%02dT00:00:00Z" % id.delete_prefix("cfg").to_i }.to_json
      else
        manifests.fetch(id).to_json
      end
    end
    retention = KamalImageRetention::RegistryRetention.new(nil, "team/app", 5000, Pathname("/unused"))
    old, blobs = retention.plan(api, { tags: tags, revisions: manifests.keys.to_set }, 3, Set["cfg2"], "registry/team/app", Set.new)
    assert_equal %w[release1 release4 release5].sort, old.sort
    assert_includes retention.copies.fetch("%040x" % 2), "cfg2"
    refute retention.copies.key?("%040x" % 1)
    assert_includes blobs, "cfg1"
    refute_includes blobs, "cfg2"
  end
end

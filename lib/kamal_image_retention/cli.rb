# frozen_string_literal: true

module KamalImageRetention
  module CLI
    def self.run(argv)
      destination = ENV["KAMAL_DESTINATION"].presence
      config_file = "config/deploy.yml"
      apply = false
      build_only = false
      local_count = ENV["KAMAL_RETAIN_LOCAL"]
      include_uncommitted = ENV["KAMAL_RETAIN_UNCOMMITTED"] == "1"
      OptionParser.new do |opts|
        opts.banner = "Usage: kamal-retain-images [options]"
        opts.on("--keep-local N", "Keep N recent builds locally (minimum 1)") { |value| local_count = value }
        opts.on("--include-uncommitted", "Age out Kamal temporary builds") { include_uncommitted = true }
        opts.on("--build-only", "Keep registry access read-only even with --apply") { build_only = true }
        opts.on("-d DESTINATION") { |value| destination = value }
        opts.on("-c FILE") { |value| config_file = value }
        opts.on("--apply") { apply = true }
      end.parse!(argv)
      abort "Unexpected argument: #{argv.first}" unless argv.empty?
      abort "Invalid local retention count" if local_count && !local_count.match?(/\A[1-9]\d*\z/)

      config = Kamal::Configuration.create_from(config_file: Pathname(config_file), destination: destination)
      abort "Kamal service differs from hook" if ENV["KAMAL_SERVICE"].present? && ENV["KAMAL_SERVICE"] != config.service
      selected = ENV.fetch("KAMAL_HOSTS", "").split(",")
      abort "Hook hosts differ from configuration" unless (selected - config.all_hosts).empty?
      deployed = selected.empty? ? config.app_hosts : config.app_hosts & selected
      return if deployed.empty?

      local = DockerHost.new
      hosts = config.app_hosts.to_h { |host| [ host, DockerHost.new(host, config.ssh) ] }
      endpoint = URI.parse("http://#{config.registry.server}") if config.registry.server.present?
      registry_host = endpoint&.hostname unless config.registry.local?
      state = Pathname(Dir.home).join(".cache", "docker-release-retention")
      state.mkpath
      state.join("coordinator.lock").open("a") do |lock|
        lock.flock(File::LOCK_EX)
        local_used = local.inventory(config.run_directory)
        remote = Set.new
        hosts.each_value { |h| h.open { remote.merge(h.inventory(config.run_directory)) } }
        used = local_used | remote
        copies = {}
        if endpoint && (registry_host.nil? || deployed.include?(registry_host))
          host = registry_host ? hosts.fetch(registry_host) : local
          registry_state = state.join(Digest::SHA256.hexdigest(config.registry.server))
          registry_state.mkpath
          host.open do
            retention = RegistryRetention.new(host, config.image, endpoint.port, registry_state,
              include_uncommitted: include_uncommitted)
            summary = retention.clean(config.repository, config.retain_containers, used, apply && !build_only, config.run_directory)
            copies = retention.copies if local_count && !summary[:deferred]
            puts "#{config.repository} registry #{summary.to_json}"
          end
        end
        count = local_count ? local_count.to_i : config.retain_containers
        old = Releases.clean_build(local, config.repository, count, local_used, apply,
          remote: remote, copies: copies, include_uncommitted: include_uncommitted,
          release_alias: ENV["KAMAL_RETAIN_RELEASE_ALIAS"].presence)
        puts "#{config.repository} build machine #{ { obsolete_tags: old }.to_json}"
        if ENV["KAMAL_RETAIN_UNPREFIXED"] == "1" && config.image != config.repository
          old = Releases.clean_build(local, config.image, count, used, apply, include_uncommitted: include_uncommitted)
          puts "#{config.image} build machine #{ { obsolete_tags: old }.to_json}"
        end
      end
    end
  end
end

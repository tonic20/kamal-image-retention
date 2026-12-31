# frozen_string_literal: true

module KamalImageRetention
  module Releases
    COMMIT = /\A(?:[a-f0-9]{40}|[a-f0-9]{64})\z/
    UNCOMMITTED = /\A(?:[a-f0-9]{40}|[a-f0-9]{64})_uncommitted_[a-f0-9]{16}\z/

    def self.protected_tags(tags, count, used, repository, include_uncommitted: false)
      commits = tags.select { |tag, _| tag.match?(COMMIT) }.values.uniq
      builds = commits.dup
      builds |= tags.select { |tag, _| tag.match?(UNCOMMITTED) }.values if include_uncommitted
      ordered = builds.sort_by { |id| [ yield(id), id ] }
      # Temporary builds must never displace a committed rollback candidate.
      keep = (ordered.last(count) | (ordered & commits).last(count)).to_set
      tags.each do |tag, id|
        managed = tag.match?(COMMIT) || (include_uncommitted && tag.match?(UNCOMMITTED))
        keep << id if !managed || used.include?(id) || used.include?("#{repository}:#{tag}")
      end
      keep
    end

    def self.clean_build(host, repository, count, used, apply, remote: Set.new, copies: {}, include_uncommitted: false, release_alias: nil)
      ids = host.docker("image", "ls", "-aq", "--no-trunc", "--filter", "reference=#{repository}:*").split
      tags, dates, aliases_by_id = {}, {}, {}
      host.inspect_rows("image", ids, "{{.Id}} {{.Created}} {{json .RepoTags}}").each do |row|
        id, date, aliases = row.split(" ", 3)
        dates[id] = Time.iso8601(date)
        aliases_by_id[id] = Array(JSON.parse(aliases))
        aliases_by_id[id].each do |ref|
          repo, _, tag = ref.rpartition(":")
          tags[tag] = id if repo == repository
        end
      end
      pins = used.dup
      tags.each do |tag, id|
        next unless remote.include?(id) || remote.include?("#{repository}:#{tag}")
        pins << id unless copies[tag]&.include?(id)
      end
      keep = protected_tags(tags, count, pins, repository, include_uncommitted: include_uncommitted) { |id| dates.fetch(id) }
      old = tags.reject { |_, id| keep.include?(id) }
      removals = {}
      old.each do |tag, id|
        removals["#{repository}:#{tag}"] = id
        next unless release_alias && tag.match?(COMMIT)
        ref = "#{release_alias}:release-#{tag[0, 7]}"
        next if used.include?(ref) || remote.include?(ref)
        removals[ref] = id if aliases_by_id.fetch(id).include?(ref)
      end
      if apply
        removals.each do |ref, id|
          host.docker("image", "rm", ref) if host.docker("image", "inspect", "-f", "{{.Id}}", ref) == id
        end
      end
      removals.size
    end
  end
end

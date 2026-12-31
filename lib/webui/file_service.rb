# frozen_string_literal: true

require 'uri'
require_relative 'errors'

module Lich
  module WebUI
    # Session-scoped, owner-attributed file roots with realpath containment.
    class FileService
      EXTENSIONS = {
        '.png' => 'image/png', '.jpg' => 'image/jpeg', '.jpeg' => 'image/jpeg',
        '.gif' => 'image/gif', '.webp' => 'image/webp', '.bmp' => 'image/bmp',
        '.svg' => 'image/svg+xml',
      }.freeze
      ALIAS_PATTERN = /\A[A-Za-z0-9_-]{1,128}\z/
      URL_PATTERN = %r{\A/files/([A-Za-z0-9_-]{1,128})/(.+)\z}
      # Seconds a URL accepted by #served_url? is trusted before its path is
      # fully resolved again; see #served_url?.
      SERVED_URL_TTL = 2.0
      # Most URLs #served_url? remembers; all are forgotten when a new one would exceed it.
      SERVED_URL_LIMIT = 4096

      # Resolves the explicit filesystem roots allowed for later image registration.
      # @param application_roots [Array<String>] application-approved directories
      # @param user_allowlist [Array<String>] additional user-approved directories
      # @param logger [#call, nil] optional diagnostic sink
      def initialize(application_roots:, user_allowlist: [], logger: nil)
        @application_roots = resolve_roots(application_roots)
        @user_allowlist = resolve_roots(user_allowlist)
        @logger = logger || proc { |_level, _message| }
        @routes = {}
        # Owners already revoked, by identity; weak so ended scripts are not retained.
        @revoked_owners = ObjectSpace::WeakMap.new
        # Bumped by every route change; a URL remembered under an older generation is checked again.
        @generation = 0
        # url => [generation, unresolved path, monotonic expiry], for #served_url?
        @served_urls = {}
        @mutex = Mutex.new
      end

      # Registers an allowed image root without replacing another owner's route.
      # The same owner may update its alias; revocation releases it for reuse.
      # A revoked owner is terminal: the check and insertion share the route
      # lock with #revoke_owner, so a late callback cannot re-register.
      # @param alias_name [String, Symbol] URL path segment unique within this service
      # @param directory [String] existing image directory
      # @param owner [Object] lifetime identity responsible for the route
      # @param script_root [String, nil] additional permitted script directory
      # @return [String] relative URL prefix for this alias
      # @raise [Error] when the root is disallowed, the owner was revoked, or another owner holds the alias
      # @raise [ArgumentError] when the alias, owner or directory is invalid
      def register(alias_name, directory, owner:, script_root: nil)
        alias_string = alias_name.to_s
        raise ArgumentError, 'file alias has invalid syntax' unless alias_string.match?(ALIAS_PATTERN)
        raise ArgumentError, 'owner is required' unless owner

        root = resolve_directory(directory)
        permitted = permitted_roots(script_root).any? { |allowed| within?(root, allowed, allow_root: true) }
        unless permitted
          log(:warning, "WebUI file root refused owner=#{owner_label(owner)} reason=outside_allowlist")
          raise Error.new('file root is outside registered application, script, and user roots', owner: owner_label(owner))
        end

        @mutex.synchronize do
          if @revoked_owners.key?(owner)
            raise Error.new('file routes cannot be registered after the owner terminated', owner: owner_label(owner))
          end

          existing = @routes[alias_string]
          if existing && !existing[:owner].equal?(owner)
            raise Error.new('file alias is already registered to another owner', owner: owner_label(owner))
          end
          @routes[alias_string] = { root: root, owner: owner, owner_id: owner.object_id }
          @generation += 1
        end
        "/files/#{alias_string}/"
      end

      # Revokes an alias only when it belongs to this exact owner object.
      # @return [Boolean] whether an owned registration was removed
      def unregister(alias_name, owner:)
        @mutex.synchronize do
          route = @routes[alias_name.to_s]
          return false unless route && route[:owner].equal?(owner)

          @routes.delete(alias_name.to_s)
          @generation += 1
          true
        end
      end

      # Revokes all file aliases belonging to the terminating owner and refuses
      # its later registrations.
      # @return [void]
      def revoke_owner(owner)
        @mutex.synchronize do
          @revoked_owners[owner] = true
          @routes.delete_if { |_name, route| route[:owner].equal?(owner) }
          @generation += 1
        end
      end

      # Resolves an image route after one URL decode and lexical/realpath containment checks.
      # HTTP authentication is enforced by Server before calling this resolver.
      # @param alias_name [String] registered route alias
      # @param encoded_relative_path [String] URL-encoded path beneath the alias root
      # @return [Array, nil] path, MIME type, and owner label; nil for an invalid/missing file
      def resolve(alias_name, encoded_relative_path)
        locate(alias_name, encoded_relative_path)&.drop(1)
      end

      # Resolves a /files/ URL through the same bounded alias/path checks.
      # @return [Array, nil] path, MIME type, and owner label, or nil
      def resolve_url(url)
        locate_url(url)&.drop(1)
      end

      # Whether a /files/ URL names a file this service serves, for a render's
      # check of its image sources. A page shows the same images on every render
      # and File.realpath is slow on some systems (about 0.5 ms on Windows), so an
      # accepted URL is remembered. Until SERVED_URL_TTL passes, a remembered URL
      # costs one File.file? on its unresolved path, which still notices the file,
      # or a link to it, being removed. Any route change (register, unregister,
      # revoke_owner, clear!) makes every remembered URL be resolved again, and a
      # refusal is never remembered.
      #
      # What the TTL can miss is the path coming to resolve elsewhere while it
      # still names a file, such as a symlink retargeted outside the root. A render
      # can accept such a URL for up to SERVED_URL_TTL. The browser's request for
      # it is still refused: the server authorizes every request with #resolve,
      # which does not use this memo.
      # @param url [String] served image URL from a component or layer
      # @return [Boolean] whether the URL names a served file
      def served_url?(url)
        url = url.to_s
        now = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        generation, entry = @mutex.synchronize { [@generation, @served_urls[url]] }
        return true if entry && entry[0] == generation && entry[2] > now && File.file?(entry[1])

        located = locate_url(url)
        @mutex.synchronize do
          if located
            @served_urls.clear if @served_urls.size >= SERVED_URL_LIMIT && !@served_urls.key?(url)
            @served_urls[url] = [generation, located.first, now + SERVED_URL_TTL].freeze
          else
            @served_urls.delete(url)
          end
        end
        !located.nil?
      end

      # Revokes all image routes during host shutdown.
      # @return [void]
      def clear!
        @mutex.synchronize do
          @routes.clear
          @generation += 1
        end
      end

      private

      # Resolves an image route as #resolve does, also returning the unresolved path.
      # @return [Array, nil] unresolved path, real path, MIME type, and owner label, or nil
      # @api private
      def locate(alias_name, encoded_relative_path)
        route = @mutex.synchronize { @routes[alias_name.to_s]&.dup }
        return nil unless route

        relative_path = URI::DEFAULT_PARSER.unescape(encoded_relative_path.to_s)
        return nil if relative_path.empty? || relative_path.include?("\0")
        return nil if relative_path.start_with?('/', '\\', '~') || relative_path.match?(/\A[A-Za-z]:/)

        content_type = EXTENSIONS[File.extname(relative_path).downcase]
        return nil unless content_type

        lexical = File.expand_path(relative_path, route[:root])
        return nil unless within?(lexical, route[:root], allow_root: false)

        candidate = File.realpath(lexical)
        return nil unless within?(candidate, route[:root], allow_root: false)
        return nil unless File.file?(candidate)

        [lexical, candidate, content_type, owner_label(route[:owner])]
      rescue ArgumentError, Errno::ENOENT, Errno::EACCES
        nil
      end

      def locate_url(url)
        match = url.to_s.match(URL_PATTERN)
        return nil unless match

        locate(match[1], match[2])
      end

      def permitted_roots(script_root)
        roots = @application_roots + @user_allowlist
        roots << resolve_directory(script_root) if script_root
        roots
      end

      def resolve_roots(roots)
        Array(roots).map { |root| resolve_directory(root) }.freeze
      end

      def resolve_directory(directory)
        root = File.realpath(directory.to_s)
        raise ArgumentError, "file root is not a directory: #{directory}" unless File.directory?(root)

        root
      rescue Errno::ENOENT, Errno::EACCES
        raise ArgumentError, "file root does not resolve: #{directory}"
      end

      # Checks expanded or resolved paths at a directory boundary, including filesystem roots.
      # @param candidate [String] expanded or resolved path to test
      # @param root [String] canonical allowed directory
      # @param allow_root [Boolean] whether the directory itself is allowed
      # @return [Boolean] whether the path is contained
      # @api private
      def within?(candidate, root, allow_root:)
        prefix = root.end_with?(File::SEPARATOR) ? root : "#{root}#{File::SEPARATOR}"
        candidate == root ? allow_root : candidate.start_with?(prefix)
      end

      def owner_label(owner)
        Diagnostics.owner_label(owner)
      end

      def log(level, message)
        Diagnostics.log(@logger, level, message)
      end
    end
  end
end

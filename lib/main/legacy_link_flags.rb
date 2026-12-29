# frozen_string_literal: true

module Lich
  module Main
    # The command-line flags that link Lich into the Simutronics launcher
    # (SGE) and .sal files, or undo that. They are deprecated and will be
    # removed: logging in from Lich, or launching Lich from Saga, has made
    # the linking unnecessary (issue #2388).
    module LegacyLinkFlags
      # The deprecated flags, matched exactly as ArgvOptions matches them.
      FLAGS = %w[
        --link-to-sge --unlink-from-sge --link-to-sal --unlink-from-sal --install --uninstall
      ].freeze
      # Where the removal is discussed.
      ISSUE_URL = 'https://github.com/elanthia-online/lich-5/issues/2388'

      # @param arg [String] one command-line argument
      # @return [Boolean] whether +arg+ is one of the deprecated flags
      def self.deprecated?(arg)
        FLAGS.include?(arg)
      end

      # @param flag [String] one of FLAGS
      # @return [String] the warning for +flag+
      def self.deprecation_message(flag)
        "warning: #{flag} is deprecated and will be removed in a future Lich release. " \
          'Lich no longer needs to be linked into the Simutronics launcher (SGE) or .sal files: ' \
          'log in from the Lich login window, or launch Lich from Saga. ' \
          'To undo an earlier link, run Lich once with --uninstall before that release. ' \
          "See #{ISSUE_URL}"
      end

      # Writes the deprecation warning for +arg+ to the Lich log, and to
      # stdout when that is a terminal (as the flags report their result).
      # Does nothing for any other argument.
      #
      # @param arg [String] one command-line argument
      # @param out [IO] where a terminal user sees the warning
      # @return [Boolean] whether a warning was written
      def self.warn_if_deprecated(arg, out: $stdout)
        return false unless deprecated?(arg)

        message = deprecation_message(arg)
        Lich.log(message)
        out.puts(message) if out.isatty
        true
      end
    end
  end
end

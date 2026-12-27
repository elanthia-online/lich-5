# frozen_string_literal: true

module Lich
  module Main
    # Recognises an HTTP request line so the detachable-client listener can drop a
    # connection that is a web browser rather than a game frontend.
    #
    # The detachable listener (+handle_detachable_client+ in lib/global_defs.rb)
    # speaks a raw line protocol: every line a connected peer sends that is not a
    # +SET_FRONTEND_*+ directive is dispatched as a game command, and +;e+ lines run
    # arbitrary Ruby. The listener binds to loopback by default, which stops a
    # remote network peer, but not a web page the user is viewing: a page's
    # cross-origin request to http://127.0.0.1:<port> arrives on this socket as an
    # HTTP message whose request line and body would otherwise be dispatched as
    # commands. A real frontend never speaks HTTP, so closing any connection whose
    # first line is an HTTP request line removes that vector as defense-in-depth --
    # independent of the browser's own Local Network Access protections, and with no
    # protocol change or frontend cooperation. It does not (and is not meant to)
    # address a non-HTTP local peer, which the unauthenticated-loopback design
    # already accepts (see +--bind-address+ / +--headless+ guidance in help_text).
    #
    # The match is deliberately narrow so it does not reject legitimate frontend
    # input. It requires a whole line to be the full HTTP/1.x request-line grammar
    # (end-anchored): an all-uppercase method, a single non-space request-target,
    # then +HTTP/<digit>+ and nothing after but the line end. The meta-commands
    # frontends send (+<c>...+, +_flag+, +_menu+, +SET_FRONTEND_*+) do not take that
    # shape, and a +GET+/+PUT+ game verb ("GET sword", "PUT gem in sack") has no
    # +HTTP/<digit>+ tail. The one residual collision is a line that happens to be
    # exactly +METHOD TARGET HTTP/<digit>+ -- e.g. a shouted "SAY HI HTTP/2"; the
    # end anchor already excludes any trailing text ("SAY HI HTTP/2 rocks"). Because
    # only the first line of a connection is tested, even that collision could at
    # most drop a single just-opened connection, which the frontend reconnects.
    #
    # @since 5.27.1
    module DetachableClientHttpGuard
      module_function

      # The RFC 7230 request-line shape: method SP request-target SP HTTP-version,
      # anchored at both ends (a trailing CR/LF and the version minor are allowed).
      # GET/POST/HEAD cover fetch, form, and WebSocket-upgrade first lines; the open
      # method class also covers OPTIONS preflights and the rest. End-anchoring keeps
      # a game line that merely contains "HTTP/..." mid-sentence from matching.
      HTTP_REQUEST_LINE = %r{\A[A-Z]{3,} \S+ HTTP/\d(?:\.\d)?\r?\n?\z}

      # Whether a line read from a detachable-client socket is an HTTP request line.
      #
      # @param line [String, nil] a line as returned by +IO#gets+ (may carry a
      #   trailing CRLF; nil at end of stream)
      # @return [Boolean]
      def http_request_line?(line)
        return false if line.nil?

        HTTP_REQUEST_LINE.match?(line)
      end
    end
  end
end

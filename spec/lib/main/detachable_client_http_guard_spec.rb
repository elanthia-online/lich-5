# frozen_string_literal: true

require 'rspec'

require_relative '../../../lib/main/detachable_client_http_guard'

RSpec.describe Lich::Main::DetachableClientHttpGuard do
  describe '.http_request_line?' do
    context 'HTTP request lines a browser would send (must be rejected)' do
      # Covers fetch/XHR, auto-submitted <form> POST, CORS preflight, and the
      # first line of a WebSocket upgrade -- every browser path leads with one.
      [
        "GET / HTTP/1.1\r\n",
        "GET /favicon.ico HTTP/1.1\r\n",
        "POST / HTTP/1.1\r\n",
        "POST /anything HTTP/1.0\r\n",
        "HEAD / HTTP/1.1\r\n",
        "OPTIONS / HTTP/1.1\r\n",
        "PUT /x HTTP/2\r\n",
        "GET /chat HTTP/1.1\r\n",          # WebSocket upgrade request line
        "GET /%3Beq%20x HTTP/1.1\r\n",     # percent-encoded target
        'GET / HTTP/1.1'                   # no trailing CRLF
      ].each do |line|
        it "rejects #{line.inspect}" do
          expect(described_class.http_request_line?(line)).to be(true)
        end
      end
    end

    context 'legitimate frontend input (must NOT be rejected)' do
      # Plain game commands, the GET/PUT game verbs, the meta-commands frontends
      # send, SET_FRONTEND_* directives, XML-ish lines, and shouted text that
      # merely contains "HTTP". None has the request-line shape.
      [
        nil,
        '',
        "\r\n",
        'look',
        'n',
        'go2 4216',
        ';list',
        ';e echo 1',
        'GET sword',
        'GET my backpack',
        'get my backpack',
        'PUT gem in my sack',
        'attack #12345',
        'incant 101',
        '<c>look',
        '<c>_flag Display Inventory Boxes 1',
        '_injury 2',
        '_menu #12345 1',
        '_STATE ON',
        'SET_FRONTEND_PID 1234',
        'SET_FRONTEND_CAPS room_element,game_links',
        "<pushStream id='thoughts'/>",
        "<dialogData id='combat'>",
        '<a exist="123" noun="sword">a sword</a>',
        'say check out HTTP/2 it is neat',
        'SAY CHECK OUT HTTP/2',            # method + multiple tokens, not a request line
        'GET A HTTP',                      # no HTTP/<digit> tail
        'WHISPER BOB HTTP/1.1 rocks',      # trailing text after the version (end-anchored out)
        "SAY HI HTTP/2 rocks\r\n",         # trailing text after the version (end-anchored out)
        'whisper bob GET / HTTP/1.1'       # does not start with a method
      ].each do |line|
        it "accepts #{line.inspect}" do
          expect(described_class.http_request_line?(line)).to be(false)
        end
      end
    end
  end
end

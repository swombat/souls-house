require "test_helper"
require "websocket/driver"

class ConnectionTest < ActionCable::Connection::TestCase

  tests ApplicationCable::Connection

  test "websocket authentication reads this instance's signed cookie" do
    session = users(:user_1).sessions.create!
    cookies.signed[LocalInstance.current.cookie(:session_id)] = session.id
    connect
    assert_equal session.user, connection.current_user
  end

  test "a valid legacy cookie cannot log into an isolated test instance" do
    session = users(:user_1).sessions.create!
    cookies.signed[:session_id] = session.id
    assert_reject_connection { connect }
  end

  test "cable websocket driver accepts RFC 6455 ticket protocols and refuses legacy draft-76 handshakes" do
    socket_class = Struct.new(:env, :url, :written) do
      def write(data)
        (self.written ||= +"") << data
      end
    end

    rfc6455_env = {
      "REQUEST_METHOD" => "GET",
      "HTTP_CONNECTION" => "Upgrade",
      "HTTP_UPGRADE" => "websocket",
      "HTTP_SEC_WEBSOCKET_VERSION" => "13",
      "HTTP_SEC_WEBSOCKET_KEY" => "dGhlIHNhbXBsZSBub25jZQ==",
      "HTTP_SEC_WEBSOCKET_PROTOCOL" => "actioncable-v1-json, #{AppCableTicket::PROTOCOL_PREFIX}abc, #{CompanionCableTicket::PROTOCOL_PREFIX}xyz"
    }
    ok_sock = socket_class.new(rfc6455_env, "wss://example.test/cable", +"")
    ok_driver = ::WebSocket::Driver.rack(ok_sock, protocols: ActionCable::INTERNAL[:protocols])
    opened = false
    ok_driver.on(:open) { opened = true }
    ok_driver.start

    assert opened
    assert_equal "actioncable-v1-json", ok_driver.protocol
    assert_includes ok_sock.written.lines.first, "101 Switching Protocols"

    draft76_env = {
      "REQUEST_METHOD" => "GET",
      "HTTP_CONNECTION" => "Upgrade",
      "HTTP_UPGRADE" => "WebSocket",
      "HTTP_SEC_WEBSOCKET_KEY1" => "4 @1  46546xW%0l 1 5",
      "HTTP_SEC_WEBSOCKET_KEY2" => "12998 5 Y3 1  .P00"
    }
    legacy_sock = socket_class.new(draft76_env, "wss://example.test/cable", +"")
    legacy_driver = ::WebSocket::Driver.rack(legacy_sock, protocols: ActionCable::INTERNAL[:protocols])
    legacy_opened = false
    legacy_driver.on(:open) { legacy_opened = true }
    legacy_driver.start

    assert_not legacy_opened
    assert_includes legacy_sock.written.lines.first, "400 Bad Request"
  end

end

# frozen_string_literal: true

# A stand-in for Win32::Registry (Ruby's win32/registry) for specs that run
# Windows registry code on any host. It follows the real API wherever Lich
# uses it:
#
# - HKEY_LOCAL_MACHINE.open(subkey, desired) yields the key and closes it
#   after the block, as the real block form does, and returns the block's
#   value. A trailing backslash on the subkey is ignored.
# - The KEY_WOW64_32KEY bit (0x0200) in +desired+ selects the 32-bit view;
#   without it the native view is read, as 64-bit Ruby sees it.
# - A missing key or value raises Error with ERROR_FILE_NOT_FOUND (2).
# - Key#read(name) returns [type, data], with REG_EXPAND_SZ data unexpanded;
#   '' names the key's default value.
# - Key#write(name, type, data) and Key#delete_value(name) change the data
#   in place; deleting a missing value raises ERROR_FILE_NOT_FOUND.
# - With +writable: false+ (a process that is not elevated), opening with
#   any KEY_WRITE bit raises Error with ERROR_ACCESS_DENIED (5), as the real
#   HKEY_LOCAL_MACHINE does.
# - With +readable: false+ (a key whose permissions refuse this user),
#   every open raises Error with ERROR_ACCESS_DENIED.
# - The constants carry the real values.
#
# Each open, read, write, delete and close is appended to +journal+ so a
# spec can check the subkey, access mask and view a lookup used, and that
# every key was closed.
module FakeWin32Registry
  KEY_WOW64_32KEY = 0x0200
  KEY_WRITE = 0x20006
  ERROR_FILE_NOT_FOUND = 2
  ERROR_ACCESS_DENIED = 5

  # Win32::Registry::Error: carries the Win32 error code.
  class Error < StandardError
    # @return [Integer] the Win32 error code
    attr_reader :code

    # @param code [Integer] the Win32 error code
    def initialize(code)
      @code = code
      super("Win32 error #{code}")
    end
  end

  # An open key.
  class Key
    # @param name [String] the subkey
    # @param values [Hash{String=>Array(Integer, Object)}] value name => [type, data]
    # @param journal [Array] the shared call log
    def initialize(name, values, journal)
      @name = name
      @values = values
      @journal = journal
    end

    # @param name [String] the value name; '' for the default value
    # @return [Array(Integer, Object)] [type, data]
    # @raise [Error] ERROR_FILE_NOT_FOUND when the value does not exist
    def read(name)
      @journal << [:read, @name, name]
      @values.fetch(name) { raise Error, ERROR_FILE_NOT_FOUND }
    end

    # @param name [String] the value name; '' for the default value
    # @param type [Integer] the REG_* type
    # @param data [Object] the data
    # @return [void]
    def write(name, type, data)
      @journal << [:write, @name, name, type, data]
      @values[name] = [type, data]
    end

    # @param name [String] the value name
    # @return [void]
    # @raise [Error] ERROR_FILE_NOT_FOUND when the value does not exist
    def delete_value(name)
      @journal << [:delete, @name, name]
      @values.delete(name) { raise Error, ERROR_FILE_NOT_FOUND }
    end

    # @return [void]
    def close
      @journal << [:close, @name]
    end
  end

  # A predefined root key such as HKEY_LOCAL_MACHINE.
  class Hive
    # @param views [Hash{Symbol=>Hash}] :native and :wow32, each subkey =>
    #   { value name => [type, data] }
    # @param journal [Array] the shared call log
    # @param writable [Boolean] whether a key may be opened for writing
    # @param readable [Boolean] whether a key may be opened at all
    def initialize(views, journal, writable: true, readable: true)
      @views = views
      @journal = journal
      @writable = writable
      @readable = readable
    end

    # @param subkey [String] backslash-separated subkey
    # @param desired [Integer] the access mask
    # @yieldparam key [Key]
    # @return [Object] the block's value
    # @raise [Error] ERROR_FILE_NOT_FOUND when the key does not exist;
    #   ERROR_ACCESS_DENIED when not readable, or asked to write and not
    #   writable
    def open(subkey, desired)
      subkey = subkey.chomp('\\')
      @journal << [:open, subkey, desired]
      raise Error, ERROR_ACCESS_DENIED unless @readable
      raise Error, ERROR_ACCESS_DENIED if !@writable && (desired & KEY_WRITE & ~0x20000).nonzero?

      view = (desired & KEY_WOW64_32KEY).zero? ? :native : :wow32
      values = @views.fetch(view).fetch(subkey) { raise Error, ERROR_FILE_NOT_FOUND }
      key = Key.new(subkey, values, @journal)
      begin
        yield key
      ensure
        key.close
      end
    end
  end

  # Builds a module shaped like Win32::Registry over the given data.
  #
  # @param native [Hash] subkey => { value name => [type, data] } in the
  #   native view
  # @param wow32 [Hash] the same for the 32-bit view
  # @param journal [Array] receives [:open, subkey, desired], [:read, subkey,
  #   name], [:write, subkey, name, type, data], [:delete, subkey, name] and
  #   [:close, subkey] entries
  # @param writable [Boolean] false for a process that is not elevated
  # @param readable [Boolean] false for keys this user may not even read
  # @return [Module]
  def self.build(native: {}, wow32: {}, journal: [], writable: true, readable: true)
    registry = Module.new
    {
      KEY_READ: 0x20019, KEY_WRITE: KEY_WRITE, KEY_ALL_ACCESS: 0xF003F,
      REG_SZ: 1, REG_EXPAND_SZ: 2, REG_BINARY: 3, REG_DWORD: 4, REG_MULTI_SZ: 7
    }.each { |name, value| registry.const_set(name, value) }
    registry.const_set(:Error, Error)
    registry.const_set(:HKEY_LOCAL_MACHINE, Hive.new({ native: native, wow32: wow32 }, journal, writable: writable, readable: readable))
    registry
  end
end

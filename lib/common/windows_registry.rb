# frozen_string_literal: true

module Lich
  module Common
    # Reads string values under HKEY_LOCAL_MACHINE through Ruby's
    # win32/registry, for the lookups Lich.get_simu_launcher and
    # Lich.find_hosts_file make on Windows, and moves one back for the
    # deprecated SGE/SAL unlink flags. It replaced their calls into the
    # Lich 4 Win32 module that lib/init.rb used to define (issue #2388).
    #
    # read_string opens keys read-only; move_string opens its key for
    # writing, which HKEY_LOCAL_MACHINE allows only an elevated process.
    # Only Windows can open them; callers check Lich.windows? first.
    # win32/registry loads on first use.
    module WindowsRegistry
      # The KEY_WOW64_32KEY access flag, which win32/registry does not define.
      # It opens the 32-bit registry view (WOW6432Node) from 64-bit Ruby and
      # changes nothing in 32-bit Ruby. Simutronics' launcher registers itself
      # there, so without it 64-bit Ruby would not find the SGE launcher.
      KEY_WOW64_32KEY = 0x0200
      # Access flags for each registry view a caller can ask for: nil is the
      # view native to this Ruby, 32 the 32-bit one.
      VIEW_FLAGS = { nil => 0, 32 => KEY_WOW64_32KEY }.freeze
      # Win32 error codes move_string tells apart.
      ERROR_FILE_NOT_FOUND = 2
      ERROR_ACCESS_DENIED = 5

      # Reads one string value as it is stored. A REG_EXPAND_SZ value comes
      # back unexpanded (%SystemRoot% stays in place), as the Lich 4 binding
      # returned it.
      #
      # @param key [String] the subkey of HKEY_LOCAL_MACHINE, backslash
      #   separated
      # @param value [String] the value name; '' reads the key's default value
      # @param view [Integer, nil] 32 for the 32-bit view; nil for the view
      #   native to this Ruby
      # @return [String, nil] the data, or nil when the key or value does not
      #   exist, cannot be opened, holds something other than a string, or
      #   win32/registry is not available
      # @raise [KeyError] for a view other than nil or 32
      def self.read_string(key, value = '', view: nil)
        access_flags = VIEW_FLAGS.fetch(view)
        registry = registry_class
        return nil unless registry

        read_from(registry, key, value, registry::KEY_READ | access_flags)
      end

      # @param registry [Class] Win32::Registry, or a spec's stand-in
      # @param key [String] the subkey of HKEY_LOCAL_MACHINE
      # @param value [String] the value name
      # @param access [Integer] the access mask to open the key with
      # @return [String, nil]
      # @api private
      def self.read_from(registry, key, value, access)
        registry::HKEY_LOCAL_MACHINE.open(key, access) do |reg|
          type, data = reg.read(value)
          data if [registry::REG_SZ, registry::REG_EXPAND_SZ].include?(type)
        end
      rescue registry::Error, TypeError
        # Error: no such key or value, or access denied. TypeError: a value
        # type win32/registry cannot read.
        nil
      end
      private_class_method :read_from

      # Says whether a non-empty string value is there, telling "not there"
      # apart from "could not look". read_string returns nil for both; the
      # SGE/SAL unlink needs the difference, so that a value it cannot read
      # is never taken for one that is gone. Reading needs no elevation.
      #
      # @param key [String] the subkey of HKEY_LOCAL_MACHINE, backslash
      #   separated
      # @param value [String] the value name; '' is the key's default value
      # @param view [Integer, nil] 32 for the 32-bit view; nil for the view
      #   native to this Ruby
      # @return [Symbol] +:present+ for a non-empty string; +:absent+ when the
      #   key or value does not exist, or holds no string or an empty one (as
      #   move_string counts +:absent+); +:unreadable+ for any other error
      #   (such as access denied), or when win32/registry is not available
      # @raise [KeyError] for a view other than nil or 32
      def self.string_state(key, value = '', view: nil)
        access_flags = VIEW_FLAGS.fetch(view)
        registry = registry_class
        return :unreadable unless registry

        state_in(registry, key, value, registry::KEY_READ | access_flags)
      end

      # @param registry [Class] Win32::Registry, or a spec's stand-in
      # @param key [String] the subkey of HKEY_LOCAL_MACHINE
      # @param value [String] the value name
      # @param access [Integer] the access mask to open the key with
      # @return [Symbol] see string_state
      # @api private
      def self.state_in(registry, key, value, access)
        registry::HKEY_LOCAL_MACHINE.open(key, access) do |reg|
          type, data = reg.read(value)
          [registry::REG_SZ, registry::REG_EXPAND_SZ].include?(type) && !data.to_s.empty? ? :present : :absent
        end
      rescue registry::Error => e
        e.code == ERROR_FILE_NOT_FOUND ? :absent : :unreadable
      rescue TypeError
        # A value type win32/registry cannot read: not a string.
        :absent
      end
      private_class_method :state_in

      # Moves a string value to another name in the same key: writes the
      # data of +from+ to +to+ with the same type, then deletes +from+. The
      # SGE/SAL unlink uses it to put back the launcher's own entry, which an
      # older Lich's link saved under another name.
      #
      # @param key [String] the subkey of HKEY_LOCAL_MACHINE, backslash
      #   separated
      # @param from [String] the value to move
      # @param to [String] where it goes; '' is the key's default value
      # @param view [Integer, nil] 32 for the 32-bit view; nil for the view
      #   native to this Ruby
      # @return [Symbol] +:moved+; +:absent+ when the key or +from+ does not
      #   exist, or +from+ is not a string or is empty (nothing changes);
      #   +:denied+ when the key cannot be opened for writing (Lich is not
      #   elevated); +:failed+ for any other error, or when win32/registry
      #   is not available
      # @raise [KeyError] for a view other than nil or 32
      def self.move_string(key, from:, to:, view: nil)
        access_flags = VIEW_FLAGS.fetch(view)
        registry = registry_class
        return :failed unless registry

        move_in(registry, key, from, to, registry::KEY_READ | registry::KEY_WRITE | access_flags)
      end

      # @param registry [Class] Win32::Registry, or a spec's stand-in
      # @param key [String] the subkey of HKEY_LOCAL_MACHINE
      # @param from [String] the value to move
      # @param to [String] where it goes
      # @param access [Integer] the access mask to open the key with
      # @return [Symbol] see move_string
      # @api private
      def self.move_in(registry, key, from, to, access)
        registry::HKEY_LOCAL_MACHINE.open(key, access) do |reg|
          type, data = reg.read(from)
          next :absent unless [registry::REG_SZ, registry::REG_EXPAND_SZ].include?(type) && !data.to_s.empty?

          reg.write(to, type, data)
          reg.delete_value(from)
          :moved
        end
      rescue registry::Error => e
        case e.code
        when ERROR_FILE_NOT_FOUND then :absent
        when ERROR_ACCESS_DENIED then :denied
        else :failed
        end
      rescue TypeError
        # A value type win32/registry cannot read.
        :absent
      end
      private_class_method :move_in

      # Win32::Registry, loading win32/registry unless it is already loaded
      # (or a spec has put a stand-in in its place).
      #
      # @return [Class, nil] nil when win32/registry cannot be loaded; the
      #   reason goes to the Lich log
      # @api private
      def self.registry_class
        require 'win32/registry' unless defined?(::Win32::Registry)
        ::Win32::Registry
      rescue LoadError => e
        Lich.log("error: cannot read the Windows registry: #{e.message}") if Lich.respond_to?(:log)
        nil
      end
      private_class_method :registry_class
    end
  end
end

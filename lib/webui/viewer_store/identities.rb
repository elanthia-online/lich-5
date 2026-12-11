# frozen_string_literal: true

module Lich
  module WebUI
    class ViewerStore
      # Control identities of one delivered tree (see #control_identities). An
      # identity is independent of position, so a control keeps it when an
      # unkeyed sibling inserted or removed before it moves its ID. Every
      # identity is unique within its tree. A position records, at each level of
      # a component's path, what surrounds it (#identity_positions).
      # Properties a viewer can change (contract scope :viewer, in any component).
      # They never enter an identity or a content digest. app.js VIEWER_PROPERTIES
      # lists the same names.
      VIEWER_PROPERTIES = Contract.schemas.each_value.flat_map do |schema|
        schema[:properties].select { |_name, definition| definition[:scope] == :viewer }.keys
      end.uniq.freeze

      ControlIdentities = Data.define(:by_cid, :key_by_cid, :cid_by_key, :position_by_cid, :sign_by_cid, :context_by_cid) do
        # Whether a look-alike is still in the same place: at every level, the
        # same content before it and the same content of its own; and when an
        # unkeyed sibling with the same content followed it, the same content up
        # to that sibling too, so neither its own removal nor a roll of rows lets
        # that sibling slide into its ID.
        # @param earlier [Array] positions as linked levels, ending in []
        # @param later [Array] positions as linked levels, ending in []
        # @return [Boolean]
        def self.same_place?(earlier, later)
          until earlier.empty? || later.empty?
            (was, earlier), (now, later) = earlier, later
            if was.first == :keyed || now.first == :keyed
              return false unless was == now
            else
              return false unless was[0] == now[0] && was[1] == now[1] && (was[2].nil? || was[2] == now[2])
            end
          end
          earlier.empty? && later.empty?
        end

        # @param cid [String] component ID
        # @return [Array, nil] identity, or nil when absent or not distinguishable
        def [](cid)
          by_cid[cid]
        end

        # @param identity [Array] identity from this or another tree
        # @param key [Integer] that identity's digest
        # @return [String, nil] ID of the component here with exactly that identity
        def find(identity, key)
          cid = cid_by_key[key]
          cid if cid && by_cid[cid] == identity
        end

        # Finds where a control of an earlier tree is in this one. A control with
        # an identity is the component with that identity here, at the same ID or
        # another, or nowhere. A look-alike, which has none, keeps its ID only
        # while it is in the same place (.same_place?) and the component there
        # now is not another control the earlier tree could tell apart.
        #
        # Without keys, two things cannot be told apart: look-alikes that match
        # in every visible way trading places, and a control with no look-alike
        # whose surroundings changed (one row replaced by another in a list of
        # one). Key controls that stand for data.
        # @param earlier [ControlIdentities] identities of the earlier tree
        # @param cid [String] the control's ID in the earlier tree
        # @return [String, nil] its ID here, or nil when gone or not distinguishable
        def locate(earlier, cid)
          identity = earlier[cid]
          return find(identity, earlier.key_by_cid[cid]) if identity

          was = earlier.position_by_cid[cid]
          now = position_by_cid[cid]
          return unless was && now && ControlIdentities.same_place?(was, now)

          current = self[cid]
          cid unless current && earlier.find(current, key_by_cid[cid])
        end
      end

      private

      # Identifies every component of a delivered tree by what makes it the same
      # control from one tree to the next, independent of its position. Unkeyed
      # components take positional IDs (TreeBuilder#component), so an inserted or
      # removed sibling hands an ID to a neighbour; an identity never moves with it.
      #
      # At each step of a component's path the identity holds one token:
      # - a keyed step: its ID segment, type and key (a key never moves; a
      #   keyed control keeps its identity when relabelled);
      # - an unkeyed step: its type and label, when no other unkeyed sibling has
      #   the same type and label and the same types and labels along the rest of
      #   the path;
      # - otherwise a digest of the step's whole visible content (every property
      #   but VIEWER_PROPERTIES, throughout its subtree), when no such look-alike
      #   sibling has the same content.
      # When look-alikes have the same content too, the component cannot be told
      # apart from them and has no identity (nil); ControlIdentities#locate finds
      # it again only at its own ID. Look-alikes are compared without positions,
      # which makes every identity unique in its tree; should two components
      # ever share one, both get none. Values a viewer can change never enter an
      # identity. Mirrors controlIdentities in app.js.
      # @param tree [Component] delivered page tree
      # @return [ControlIdentities] identities of every component
      # @api private
      def control_identities(tree)
        memo = { signs: {}.compare_by_identity, sign_keys: {}.compare_by_identity, digests: {}.compare_by_identity }
        by_cid = { tree.cid => [].freeze }
        key_by_cid = { tree.cid => 0 }
        identity_entries(tree, memo).each do |node, _path, tokens, key|
          by_cid[node.cid] = tokens
          key_by_cid[node.cid] = key if tokens
        end
        counts = Hash.new(0)
        key_by_cid.each_value { |key| counts[key] += 1 }
        cid_by_key = {}
        key_by_cid.each { |cid, key| counts[key] == 1 ? cid_by_key[key] = cid : by_cid[cid] = nil }
        positions = { tree.cid => [].freeze }
        identity_positions(tree, memo, positions[tree.cid], positions)
        signs = tree.each.to_h { |node| [node.cid, identity_sign(node, memo)] }
        ControlIdentities.new(by_cid.freeze, key_by_cid.freeze, cid_by_key.freeze, positions.freeze, signs.freeze,
                              identity_contexts(tree, memo).freeze)
      end

      # Digests each component's visible content with its container's (the page
      # itself, which holds everything, excepted), so a value set aside for a
      # vanished control returns only to a control that reappears looking as it
      # did, in a row or section looking as it did.
      # @param tree [Component] delivered page tree
      # @param memo [Hash] per-tree caches
      # @return [Hash{String => Integer}] context digest by component ID
      # @api private
      def identity_contexts(tree, memo)
        contexts = { tree.cid => identity_digest(tree, memo) }
        pending = [tree]
        until pending.empty?
          parent = pending.pop
          parent.children.each do |child|
            surroundings = parent.equal?(tree) ? 0 : identity_digest(parent, memo)
            contexts[child.cid] = [surroundings, identity_digest(child, memo)].hash
            pending << child
          end
        end
        contexts
      end

      # Lists every node below +parent+ with a digest of its path (steps, types
      # and labels), its tokens from parent's child down to it, and a digest of
      # those tokens. Digests only group and index: two paths sharing one count
      # as look-alikes, and an index hit is checked against the tokens, so a
      # shared digest fails closed. Tokens are linked lists ([head, rest]) that
      # share their tails, so each level adds one pair per node, not a copy.
      # @param parent [Component] subtree root
      # @param memo [Hash] per-tree caches of signs and content digests
      # @return [Array<Array(Component, Integer, Array, Integer)>] node, path digest, tokens (nil once ambiguous), token digest
      # @api private
      def identity_entries(parent, memo)
        children = parent.children.map do |child|
          entries = identity_entries(child, memo)
          entries.unshift([child, 0, [].freeze, 0])
          [child, !child.props[:key].nil?, entries]
        end
        looks = Hash.new(0)
        children.each do |child, keyed, entries|
          next if keyed

          # One count per sibling: a sibling holding two matching nodes (two rows
          # below one container) is still one sibling; those rows are told
          # apart one level down.
          sign = identity_sign_key(child, memo)
          entries.map { |entry| entry[1] }.uniq.each { |path| looks[[sign, path].hash] += 1 }
        end
        alike = Hash.new(0)
        children.each do |child, keyed, entries|
          next if keyed

          sign = identity_sign_key(child, memo)
          entries.map { |entry| entry[1] }.uniq.each do |path|
            alike[[sign, path, identity_digest(child, memo)].hash] += 1 if looks[[sign, path].hash] > 1
          end
        end
        children.flat_map do |child, keyed, entries|
          sign = identity_sign(child, memo)
          sign_key = identity_sign_key(child, memo)
          step = keyed ? [:key, identity_segment(parent, child)].hash : 0
          entries.map do |node, path, tokens, key|
            token, token_key = identity_token(parent, child, keyed, sign, sign_key, path, looks, alike, memo)
            found = token && tokens
            [node, [step, sign_key, path].hash, found && [token, tokens].freeze, found ? [token_key, key].hash : 0]
          end
        end
      end

      # The token for +child+'s step on the path to one of its nodes.
      # @return [Array(Array, Integer), nil] token and its digest, or nil when ambiguous
      # @api private
      def identity_token(parent, child, keyed, sign, sign_key, path, looks, alike, memo)
        if keyed
          segment = identity_segment(parent, child)
          [[:keyed, segment].freeze, [1, segment].hash]
        elsif looks[[sign_key, path].hash] == 1
          [[:unique, sign].freeze, [2, sign_key].hash]
        elsif alike[[sign_key, path, identity_digest(child, memo)].hash] == 1
          [[:content, sign, identity_digest(child, memo)].freeze, [3, sign_key, identity_digest(child, memo)].hash]
        end
      end

      # Records, for each node below +parent+, what surrounds it at each level of
      # its path, as a linked list of levels. A keyed level is its ID segment,
      # type and key (a key never moves). An unkeyed level is a digest of the
      # content of the unkeyed siblings before it, a digest of its own content,
      # and, when an unkeyed sibling with the same content follows, a digest of
      # the content up to that sibling (nil otherwise).
      # @param parent [Component] subtree root
      # @param memo [Hash] per-tree caches
      # @param levels [Array] position of +parent+
      # @param positions [Hash{String => Array}] filled with each node's position
      # @return [void]
      # @api private
      def identity_positions(parent, memo, levels, positions)
        unkeyed = parent.children.select { |child| child.props[:key].nil? }
        before = [0]
        unkeyed.each { |child| before << [before.last, identity_digest(child, memo)].hash }
        following = {}
        upto = Array.new(unkeyed.length)
        (unkeyed.length - 1).downto(0) do |index|
          own = identity_digest(unkeyed[index], memo)
          upto[index] = following[own] && before[following[own]]
          following[own] = index
        end
        index = -1
        parent.children.each do |child|
          level = if child.props[:key].nil?
                    index += 1
                    [before[index], identity_digest(child, memo), upto[index]].freeze
                  else
                    [:keyed, identity_segment(parent, child)].freeze
                  end
          positions[child.cid] = [level, levels].freeze
          identity_positions(child, memo, positions[child.cid], positions)
        end
      end

      # A keyed step's own ID segment (its type and key, TreeBuilder#component),
      # which stays put when an unkeyed ancestor's position changes.
      # @param parent [Component] the step's parent
      # @param child [Component] the keyed step
      # @return [String] segment of the child's ID below its parent
      # @api private
      def identity_segment(parent, child)
        child.cid.delete_prefix("#{parent.cid}/")
      end

      # @param node [Component] delivered component
      # @param memo [Hash] per-tree caches
      # @return [Array] type and label
      # @api private
      def identity_sign(node, memo)
        memo[:signs][node] ||= [node.type, node.props[:label]].freeze
      end

      # @param node [Component] delivered component
      # @param memo [Hash] per-tree caches
      # @return [Integer] digest of the node's type and label
      # @api private
      def identity_sign_key(node, memo)
        memo[:sign_keys][node] ||= identity_sign(node, memo).hash
      end

      # Digests a subtree's visible content: every property but those a viewer
      # can change (VIEWER_PROPERTIES), throughout the subtree.
      # @param node [Component] delivered component
      # @param memo [Hash] per-tree caches
      # @return [Integer] content digest
      # @api private
      def identity_digest(node, memo)
        memo[:digests][node] ||= [
          node.type, node.props.except(*VIEWER_PROPERTIES), node.children.map { |child| identity_digest(child, memo) }
        ].hash
      end
    end
  end
end

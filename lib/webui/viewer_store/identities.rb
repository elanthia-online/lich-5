# frozen_string_literal: true

module Lich
  module WebUI
    class ViewerStore
      # Properties a viewer can change (contract scope :viewer, in any component).
      # They never enter a content digest, in any component: a property a script
      # sets under one of these names elsewhere (a progress bar's value) is left
      # out too, so rows differing only in it count as look-alikes and a stale
      # click on one is refused. app.js VIEWER_PROPERTIES lists the same names.
      VIEWER_PROPERTIES = Contract.schemas.each_value.flat_map do |schema|
        schema[:properties].select { |_name, definition| definition[:scope] == :viewer }.keys
      end.uniq.freeze

      # Aligns two sibling sequences the way a diff aligns lines, and reports
      # only what every longest alignment agrees on. Mirrors alignSiblings in
      # app.js.
      module SiblingAlignment
        # Upper bound on the cells the alignments between one pair of trees may
        # compute together. Past it, nothing more aligns, so a control in a change
        # that large is refused rather than guessed.
        CELL_LIMIT = 1_000_000

        module_function

        # Aligns +earlier+ with +later+. An element is followed when every
        # longest common subsequence matches it, and always to the same element.
        # An element that no longest alignment matches (its content changed, or
        # it was removed or added) is paired by position only inside a stretch
        # between followed elements that holds the same number of such elements
        # on both sides; anything else is not followed.
        # @param earlier [Array<Integer>] step digests of the earlier siblings
        # @param later [Array<Integer>] step digests of the later siblings
        # @param budget [Array(Integer)] cells left for this pair of trees, spent here
        # @return [Array<Integer, nil>] index in +later+ for each earlier sibling, or nil
        def map(earlier, later, budget = [CELL_LIMIT])
          return Array.new(earlier.length) { |index| index } if earlier == later

          matched = matches(earlier, later, budget)
          return Array.new(earlier.length) unless matched

          followed, old_used, new_used = matched
          pair_gaps!(followed, old_used, new_used)
          followed
        end

        # #longest_matches over only the elements whose content the other side
        # also has: the rest can never match, so leaving them out changes no
        # longest alignment and keeps a list of changed rows cheap.
        # @return [Array(Array, Array, Array), nil] as #longest_matches, by full index
        def matches(earlier, later, budget)
          seen = later.to_h { |step| [step, true] }
          olds = earlier.each_index.select { |index| seen[earlier[index]] }
          shared = olds.to_h { |index| [earlier[index], true] }
          news = later.each_index.select { |index| shared[later[index]] }
          left = olds.map { |index| earlier[index] }
          right = news.map { |index| later[index] }
          found = left == right ? [Array.new(left.length) { |index| index }, Array.new(left.length, true), Array.new(right.length, true)] : longest_matches(left, right, budget)
          return unless found

          followed = Array.new(earlier.length)
          old_used = Array.new(earlier.length, false)
          new_used = Array.new(later.length, false)
          olds.each_with_index do |index, at|
            followed[index] = found[0][at] && news[found[0][at]]
            old_used[index] = found[1][at]
          end
          news.each_with_index { |index, at| new_used[index] = found[2][at] }
          [followed, old_used, new_used]
        end

        # Pairs, by position, the elements no longest alignment matches, inside
        # each stretch between followed elements that holds as many on both
        # sides and nothing that some alignment matches.
        # @return [void]
        def pair_gaps!(followed, old_used, new_used)
          anchors = followed.each_index.select { |index| followed[index] }
          [[-1, -1], *anchors.map { |index| [index, followed[index]] }, [followed.length, new_used.length]].each_cons(2) do |(old_from, new_from), (old_to, new_to)|
            next unless old_to - old_from == new_to - new_from
            next if (old_from + 1...old_to).any? { |index| old_used[index] } || (new_from + 1...new_to).any? { |index| new_used[index] }

            (old_from + 1...old_to).each { |index| followed[index] = new_from + index - old_from }
          end
        end

        # Longest common subsequences of the two sequences, computed in a band
        # around the diagonal that widens until it holds every longest one (an
        # alignment drifting k diagonals away needs at least k edits).
        # @param budget [Array(Integer)] cells left for this pair of trees, spent here
        # @return [Array(Array, Array, Array), nil] the partner every longest
        #   alignment gives each earlier element (or nil), and whether some
        #   longest alignment matches each earlier and each later element; nil
        #   once the budget is spent
        def longest_matches(earlier, later, budget = [CELL_LIMIT])
          width = [8, (earlier.length - later.length).abs].max
          loop do
            budget[0] -= 2 * ((2 * width) + 1) * (earlier.length + 1)
            return if budget[0].negative?

            result = banded(earlier, later, width)
            return result if result

            width *= 2
          end
        end

        # One banded pass; nil when an edit script within the band is longer
        # than the band, so a longest alignment may lie outside it (a band as
        # wide as the longer sequence holds the whole table).
        # @return [Array(Array, Array, Array), nil]
        def banded(earlier, later, width)
          n = earlier.length
          m = later.length
          last = 2 * width
          forward = band(n, m, width) { |i, j| earlier[i - 1] == later[j - 1] }
          length = forward[n][m - n + width]
          return if n + m - (2 * length) > width && width < [n, m].max

          backward = band(n, m, width, reverse: true) { |i, j| earlier[i] == later[j] }
          followed = Array.new(n)
          old_used = Array.new(n, false)
          new_used = Array.new(m, false)
          n.times do |i|
            ahead = forward[i]
            behind = backward[i + 1]
            partner = nil
            count = 0
            skipped = -1
            j = i - width < 0 ? 0 : i - width
            stop = i + width + 1 > m ? m : i + width + 1
            while j <= stop
              offset = j - i + width
              # Cells read -1 outside the band: (i, j) at +offset+, (i + 1, j)
              # one diagonal down, (i + 1, j + 1) on the same diagonal.
              before = offset <= last ? ahead[offset] : -1
              after = offset.positive? && offset - 1 <= last ? behind[offset - 1] : -1
              skipped = before + after if before + after > skipped
              if j < m && earlier[i] == later[j] && before + 1 + (offset <= last ? behind[offset] : -1) == length
                partner = j
                count += 1
                new_used[j] = true
              end
              j += 1
            end
            old_used[i] = count.positive?
            followed[i] = partner if count == 1 && skipped < length
          end
          [followed, old_used, new_used]
        end

        # Longest-common-subsequence lengths for prefixes (or, with +reverse+,
        # suffixes) of the two sequences, for cells within +width+ diagonals;
        # cells outside the band read as -1.
        # @return [Array<Array<Integer>>] rows by earlier index, columns by diagonal offset
        def band(n, m, width, reverse: false)
          last = 2 * width
          table = Array.new(n + 1) { Array.new(last + 1, -1) }
          step = reverse ? 1 : -1
          (reverse ? n.downto(0) : 0.upto(n)).each do |i|
            row = table[i]
            near = table[i + step] if (i + step).between?(0, n)
            from = i - width < 0 ? 0 : i - width
            to = i + width > m ? m : i + width
            j = reverse ? to : from
            while reverse ? j >= from : j <= to
              offset = j - i + width
              if reverse ? (i == n || j == m) : (i.zero? || j.zero?)
                row[offset] = 0
              else
                # (i + step, j) is one diagonal away from (i, j), (i, j + step)
                # one the other way, (i + step, j + step) on the same diagonal.
                across = (offset - step).between?(0, last) ? near[offset - step] : -1
                along = (offset + step).between?(0, last) ? row[offset + step] : -1
                best = across > along ? across : along
                diagonal = near[offset]
                best = diagonal + 1 if diagonal >= 0 && diagonal + 1 > best && yield(i, j)
                row[offset] = best
              end
              j -= step
            end
          end
          table
        end
      end

      # The shape of one delivered tree, kept per generation to find a control
      # of one tree in a later one (#locate). It holds, for each component, its
      # parent, its children, a digest of its step (a keyed child's ID segment;
      # an unkeyed child's whole visible content), its type and label, and its
      # place: at every level from the page down, the steps of the siblings
      # before it and the type and label of the container it is in, ending in
      # its own step. A place is unique in its tree; a value set aside for a
      # vanished control returns only to a control at the same place.
      ControlIdentities = Data.define(:root, :parent_by_cid, :children_by_cid, :index_by_cid, :step_by_cid, :sign_by_cid,
                                      :keyed_by_cid, :place_by_cid, :cid_by_place) do
        # Finds where a control of an earlier tree is in this one, by aligning
        # its siblings, then its parent's siblings and so on up to the page
        # (SiblingAlignment.map). A keyed step aligns only with its own key. An
        # unkeyed step aligns with the sibling that every longest alignment of
        # the siblings' content gives it; one whose content changed is paired by
        # position, with the same type and label, only where nothing around it is
        # ambiguous.
        #
        # A stale event (+strict+) is also refused when a sibling next to the
        # control vanished and another of the same type and label now stands in
        # its place, checked among
        # the control's own siblings and, while it is the only child of an
        # unkeyed wrapper, among the wrapper's: in a flat list the line a
        # control follows is what tells rows apart, so a different line moving
        # up next to it could mean it now belongs to the next row. A row whose
        # own content tells it apart, a keyed step, or a line removed with
        # nothing moving into its place does not refuse it. Values do not use
        # this, so an error line removed next to a field keeps its typed text.
        #
        # Without keys, two things cannot be told apart: look-alikes that match
        # in every visible way trading places, and a row replaced by a different
        # one in the same place with nothing else to align. Key controls that
        # stand for data.
        # @param earlier [ControlIdentities] shape of the earlier tree
        # @param cid [String] the control's ID in the earlier tree
        # @param strict [Boolean] refuse when a neighbour was replaced (stale events)
        # @return [String, nil] its ID here, or nil when gone or not distinguishable
        def locate(earlier, cid, strict: false)
          locator(earlier, strict: strict).call(cid)
        end

        # A memoizing #locate for many controls of the same earlier tree. All of
        # its alignments share one SiblingAlignment::CELL_LIMIT budget.
        # @param earlier [ControlIdentities] shape of the earlier tree
        # @param strict [Boolean] refuse when a neighbour was replaced (stale events)
        # @return [Proc] cid -> ID here, or nil
        def locator(earlier, strict: false)
          found = { earlier.root => root }
          alignments = {}
          budget = [SiblingAlignment::CELL_LIMIT]
          walk = lambda do |cid|
            return found[cid] if found.key?(cid)

            parent = earlier.parent_by_cid[cid]
            target = parent && walk.call(parent)
            found[cid] = target && step(earlier, parent, target, cid, alignment(earlier, parent, target, alignments, budget))
          end
          lambda do |cid|
            target = walk.call(cid)
            target if target && (!strict || neighbours_kept?(earlier, cid, found, alignments))
          end
        end

        private

        # The sibling alignment between +parent+'s children in +earlier+ and
        # +target+'s here, computed once per pair. A keyed sibling pairs only
        # with its own key, never by position with another: a component whose
        # key changed is a new one.
        # @return [Array<Integer, nil>]
        def alignment(earlier, parent, target, alignments, budget)
          alignments[[parent, target]] ||= begin
            olds = earlier.children_by_cid[parent]
            news = children_by_cid[target]
            map = SiblingAlignment.map(olds.map { |old| earlier.step_by_cid[old] }, news.map { |new| step_by_cid[new] }, budget)
            map.each_with_index.map do |at, index|
              keyed = at && (earlier.keyed_by_cid[olds[index]] || keyed_by_cid[news[at]])
              at unless keyed && earlier.step_by_cid[olds[index]] != step_by_cid[news[at]]
            end
          end
        end

        # The child of +target+ that +cid+, a child of +parent+ in +earlier+,
        # aligns with (with the same content, or the same type and label), or nil.
        # @return [String, nil]
        def step(earlier, _parent, target, cid, map)
          at = map[earlier.index_by_cid[cid]]
          return unless at

          candidate = children_by_cid[target][at]
          candidate if step_by_cid[candidate] == earlier.step_by_cid[cid] || sign_by_cid[candidate] == earlier.sign_by_cid[cid]
        end

        # Whether no sibling next to the located control vanished with one of
        # the same kind now in its place, among its own siblings and, while it is the only
        # child of an unkeyed wrapper, the wrapper's (#locate).
        # @return [Boolean]
        def neighbours_kept?(earlier, cid, found, alignments)
          loop do
            parent = earlier.parent_by_cid[cid]
            return true if parent.nil? || earlier.keyed_by_cid[cid]

            map = alignments[[parent, found[parent]]]
            olds = earlier.children_by_cid[parent]
            news = children_by_cid[found[parent]]
            index = earlier.index_by_cid[cid]
            at = map[index]
            return false if replaced?(earlier, olds, news, map, index - 1, at - 1)
            return false if replaced?(earlier, olds, news, map, index + 1, at + 1)
            return true unless olds.length == 1

            cid = parent
          end
        end

        # Whether the earlier sibling at +was+ vanished (aligned with nothing)
        # and the sibling now at +now+ has its type and label, as the next row's
        # line moving up into a deleted row's place does. A different kind of
        # sibling moving up (a button after a removed status line) does not count.
        # @return [Boolean]
        def replaced?(earlier, olds, news, map, was, now)
          return false unless was.between?(0, olds.length - 1) && now.between?(0, news.length - 1) && map[was].nil?

          sign_by_cid[news[now]] == earlier.sign_by_cid[olds[was]]
        end
      end

      private

      # Records the shape of a delivered tree (ControlIdentities): each
      # component's parent, children and position among them, the digest of
      # its step (a keyed child's ID segment, which never moves; an unkeyed
      # child's whole visible content, every property but VIEWER_PROPERTIES
      # throughout its subtree) and its type and label. Unkeyed components take
      # positional IDs (TreeBuilder#component), so an inserted or removed
      # sibling hands an ID to a neighbour; ControlIdentities#locate aligns
      # content instead. Mirrors treeShape in app.js.
      # @param tree [Component] delivered page tree
      # @return [ControlIdentities] shape of the tree
      # @api private
      def control_identities(tree)
        digests = {}.compare_by_identity
        parents = {}
        children = {}
        indexes = {}
        steps = {}
        signs = {}
        keyed = {}
        # A container's part of its children's places: what came before it at
        # every level and its type and label, not its whole content, so a line
        # after a hidden field changing does not move the field's place.
        anchors = { tree.cid => 0 }
        places = { tree.cid => 0 }
        tree.each do |node|
          signs[node.cid] = [node.type, node.props[:label]].freeze
          children[node.cid] = node.children.map(&:cid).freeze
          before = 0
          node.children.each_with_index do |child, index|
            parents[child.cid] = node.cid
            indexes[child.cid] = index
            keyed[child.cid] = true unless child.props[:key].nil?
            steps[child.cid] = keyed[child.cid] ? [:keyed, identity_segment(node, child)].hash : [:content, identity_digest(child, digests)].hash
            places[child.cid] = [anchors[node.cid], before, steps[child.cid]].hash
            anchors[child.cid] = [anchors[node.cid], before, child.type, child.props[:label]].hash
            before = [before, steps[child.cid]].hash
          end
        end
        ControlIdentities.new(tree.cid, parents.freeze, children.freeze, indexes.freeze, steps.freeze, signs.freeze, keyed.freeze,
                              places.freeze, places.invert.freeze)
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

      # Digests a subtree's visible content: every property but those a viewer
      # can change (VIEWER_PROPERTIES), throughout the subtree.
      # @param node [Component] delivered component
      # @param digests [Hash] per-tree cache
      # @return [Integer] content digest
      # @api private
      def identity_digest(node, digests)
        digests[node] ||= [
          node.type, node.props.except(*VIEWER_PROPERTIES), node.children.map { |child| identity_digest(child, digests) }
        ].hash
      end
    end
  end
end

# frozen_string_literal: true

module Zaniah
  module TextSystem
    # The GSUB or GPOS table of one font, applied to the glyphs of one run in logical order.
    class OpenType
      MAX_DEPTH = 8
      BASE, LIGATURE, MARK = 1, 2, 3
      IGNORE_MARKS = 8

      # A glyph while it is shaped. Marks keep the ligature and the component that they belong to.
      class Item
        attr_accessor :id, :start, :finish, :advance, :x, :y, :klass, :mask, :ignorable, :substituted, :multiplied,
          :ligature, :component, :components, :parent, :cursive, :ligated, :changed, :syllable, :category, :position, :within_word

        def initialize(id, start, finish, advance, klass, ignorable)
          @id, @start, @finish, @advance, @klass, @ignorable = id, start, finish, advance, klass, ignorable
          @x = @y = 0.0
          @mask, @ligature, @component, @components = 1, 0, 0, 1
        end

        def attach(ligature, component)
          @ligature, @component, @components = ligature, component, 1
        end
      end

      Lookup = Struct.new(:type, :flags, :subtables, :mark_set)
      Step = Struct.new(:lookup, :bit, :mask, :joiners, :within, :tags)
      # The bits tell for each glyph which steps can start at it. Most text needs only a few of them.
      Plan = Struct.new(:stages, :bits, :features, :table) do
        def feature?(tag) = features.include?(tag)

        # Whether the lookups of a feature that has its own stage take these glyphs, and no others if alone.
        def replaces?(tag, ids, alone:)
          table.replaces?(stages.find { |stage| stage.is_a?(Array) && stage.first&.tags&.include?(tag) } || [], ids, alone)
        end
      end
      Run = Struct.new(:items, :plan, :needed, :mask, :joiners, :syllable, :budget, :size, :factor, :rtl, :ligatures, :bases, :heights)

      attr_reader :data

      def initialize(font, tag)
        @font, @data, @positioning = font, font.table(tag), tag == "GPOS"
        raise Error, "unsupported OpenType layout version" unless @data.u16(0) == 1 && @data.u16(2) <= 1
        @coverages, @classes, @lookups, @lists, @plans, @rules = {}, {}, {}, {}, {}, {}
        @gdef = font.table("GDEF") if font.tables.key?("GDEF")
        @glyph_classes = class_table(@gdef, @gdef.u16(4)) if @gdef&.u16(4)&.positive?
        @mark_classes = class_table(@gdef, @gdef.u16(10)) if @gdef&.u16(10)&.positive?
        @extension, @context = @positioning ? [9, 7] : [7, 5]
      end

      def glyph_class(id) = @glyph_classes && @glyph_classes[id]

      # The first of the script tags that the table has.
      def script(tags) = [*tags, "DFLT"].find { |tag| scripts.key?(tag) }

      # Stages are lists of feature tags, or names of steps that the caller takes between them.
      # Masks limit a feature to the items that carry its bit. Joiners tells which of them a feature
      # passes: 0 for none, 1 for ZWNJ around its glyphs, 2 for both. Features within syllables do not cross them.
      def plan(scripts, language, stages, masks: {}, joiners: {}, within: [])
        @plans[[scripts, language, stages, masks, joiners]] ||= begin
          features = features(scripts, language)
          bit = -1
          steps = stages.each_with_index.map do |tags, stage|
            next tags if tags.is_a?(Symbol)
            found = Hash.new { |hash, index| hash[index] = [] }
            features.each do |tag, index, required|
              next unless tags.include?(tag) || (required && stage.zero? && stages.none? { |other| other.is_a?(Array) && other.include?(tag) })
              feature_lookups(index).each { |lookup| found[lookup] << tag }
            end
            found.sort.map do |index, names|
              Step.new(lookup(index), bit += 1, names.inject(0) { |mask, tag| mask | masks.fetch(tag, 1) },
                names.map { |tag| joiners.fetch(tag, 2) }.min, names.any? { |tag| within.include?(tag) }, names)
            end
          end
          flat = steps.grep(Array).flatten(1)
          bits = Hash.new do |hash, id|
            hash[id] = flat.inject(0) { |value, step| starts?(step.lookup, id) ? value | 1 << step.bit : value }
          end
          Plan.new(steps, bits, features.map(&:first), self)
        end
      end

      def apply(items, plan, size:, rtl: false)
        needed = needed(items, plan)
        return if needed.zero? && !block_given?
        run = Run.new(items, plan, needed, 1, 2, nil, [items.length * 1024, 16_384].max, size, size.to_f / @font.units_per_em, rtl, 0, {}, {})
        plan.stages.each do |steps|
          if steps.is_a?(Symbol)
            yield steps
            run.needed = needed(items, plan)
          else
            steps.each { |step| apply_step(run, step) unless run.needed[step.bit].zero? }
          end
        end
      end

      def replaces?(steps, ids, alone)
        (@replaced ||= {}).fetch([steps.first&.bit, ids, alone]) do |key|
          @replaced[key] = steps.any? do |step|
            step.lookup.subtables.any? { |type, at| first_coverage(type, at)&.[](ids.first)&.then { |found| takes?(type, at, found, ids, alone) } }
          end
        end
      end

      # Moves connected glyphs and attached marks with the glyphs that carry them.
      def self.settle(items, rtl: false)
        pen = 0.0
        pens = items.map { |item| pen.tap { pen += item.advance } } << pen
        items.each_index do |index|
          chain = []
          while (parent = items[index].parent)
            items[index].parent = nil
            chain << [index, parent]
            index = parent
          end
          chain.reverse_each do |child, base|
            item = items[child]
            next item.y += items[base].y if item.cursive
            item.x += items[base].x
            item.x += rtl ? pens[child + 1] - pens[base + 1] : pens[base] - pens[child]
          end
        end
      end

      private

      def needed(items, plan) = items.inject(0) { |bits, item| bits | plan.bits[item.id] }

      def takes?(type, at, found, ids, alone)
        case type
        when 4
          set = list(at + 4)[found] or return false
          list(at + set).any? do |offset|
            count = @data.u16(at + set + offset + 2)
            count == ids.length && words(at + set + offset + 4, count - 1) == ids.drop(1)
          end
        when 5, 6
          _, input, = matchers(type, at)
          rules(type, at, ids.first).any? do |before, values, after, _|
            values.length == ids.length - 1 && (!alone || (before.empty? && after.empty?)) &&
              values.each_with_index.all? { |value, index| input.call(value, ids[index + 1]) }
          end
        else ids.length == 1
        end
      end

      def words(offset, count)
        @data.check(offset, count * 2)
        Array.new(count) { |i| @data.u16(offset + i * 2) }
      end

      # A count and as many numbers.
      def list(offset) = @lists[offset] ||= words(offset + 2, @data.u16(offset)).freeze

      def records(offset, base = offset)
        count = @data.u16(offset)
        @data.check(offset + 2, count * 6)
        Array.new(count) { |i| [@data.bytes(offset + 2 + i * 6, 4), base + @data.u16(offset + 6 + i * 6)] }.to_h
      end

      def scripts = @scripts ||= records(@data.u16(4))

      # The tag, index, and necessity of each feature that the language uses.
      def features(tags, language)
        script = scripts[script(tags)] or return []
        languages = records(script + 2, script)
        system = (language && languages[language.to_s]) || (@data.u16(script).positive? && script + @data.u16(script))
        return [] unless system
        required = @data.u16(system + 2)
        indices = list(system + 4)
        indices = [required] | indices unless required == 0xffff
        base = @data.u16(6)
        count = @data.u16(base)
        @data.check(base + 2, count * 6)
        indices.uniq.map do |index|
          raise Error, "invalid OpenType feature index" if index >= count
          [@data.bytes(base + 2 + index * 6, 4), index, index == required]
        end
      end

      def feature_lookups(index)
        base = @data.u16(6)
        list((variations[index] || base + @data.u16(base + 6 + index * 6)) + 2)
      end

      # Features that a variable font replaces at its current axis values.
      def variations
        @variations ||= begin
          at = @data.u16(2) == 1 ? @data.u32(10) : 0
          coordinates = at.positive? && @font.respond_to?(:normalized_coordinates) ? @font.normalized_coordinates : []
          count = coordinates.empty? ? 0 : @data.u32(at + 4)
          @data.check(at + 8, count * 8) if count.positive?
          record = (0...count).find { |i| conditions?(at + @data.u32(at + 8 + i * 8), coordinates) }
          record ? substitutions(at + @data.u32(at + 12 + record * 8)) : {}
        end
      end

      def conditions?(at, coordinates)
        Array.new(@data.u16(at)) { |i| at + @data.u32(at + 2 + i * 4) }.all? do |condition|
          @data.u16(condition) == 1 && (value = coordinates[@data.u16(condition + 2)]) &&
            value.between?(@data.i16(condition + 4) / 16_384.0, @data.i16(condition + 6) / 16_384.0)
        end
      end

      def substitutions(at)
        count = @data.u16(at + 4)
        @data.check(at + 6, count * 6)
        Array.new(count) { |i| [@data.u16(at + 6 + i * 6), at + @data.u32(at + 8 + i * 6)] }.to_h
      end

      def lookup(index)
        @lookups[index] ||= begin
          base = @data.u16(8)
          offsets = list(base)
          raise Error, "invalid OpenType lookup index" if index >= offsets.length
          at = base + offsets[index]
          type, flags, count = words(at, 3)
          raise Error, "reserved OpenType lookup flags" unless (flags & 0xe0).zero?
          Lookup.new(type, flags, words(at + 6, count).map { |offset| subtable(type, at, offset) },
            flags & 0x10 == 0 ? nil : mark_set(@data.u16(at + 6 + count * 2)))
        end
      end

      def subtable(type, lookup, offset)
        raise Error, "null OpenType subtable" if offset.zero?
        at = lookup + offset
        return [type, at] unless type == @extension
        raise Error, "invalid OpenType extension" unless @data.u16(at) == 1
        raise Error, "recursive OpenType extension" if @data.u16(at + 2) == @extension
        [@data.u16(at + 2), at + @data.u32(at + 4)]
      end

      def mark_set(index)
        sets = @gdef && @gdef.u16(0) == 1 && @gdef.u16(2) >= 2 ? @gdef.u16(12) : 0
        raise Error, "missing GDEF mark filtering sets" if sets.zero?
        raise Error, "invalid GDEF mark filtering set" unless @gdef.u16(sets) == 1 && index < @gdef.u16(sets + 2)
        coverage_table(@gdef, sets + @gdef.u32(sets + 4 + index * 4))
      end

      def coverage(at) = @coverages[at] ||= coverage_table(@data, at)
      def classes(at) = @classes[at] ||= class_table(@data, at)

      # Tables answer for one glyph at a time because a font may cover tens of thousands.
      def coverage_table(data, at) = Hash.new { |hash, id| hash[id] = coverage_index(data, at, id) }
      def class_table(data, at) = Hash.new { |hash, id| hash[id] = class_value(data, at, id) }

      def coverage_index(data, at, glyph)
        count = data.u16(at + 2)
        case data.u16(at)
        when 1
          data.check(at + 4, count * 2)
          index = (0...count).bsearch { |i| data.u16(at + 4 + i * 2) >= glyph }
          index if index && data.u16(at + 4 + index * 2) == glyph
        when 2
          data.check(at + 4, count * 6)
          index = (0...count).bsearch { |i| data.u16(at + 6 + i * 6) >= glyph } or return
          first, last = data.u16(at + 4 + index * 6), data.u16(at + 6 + index * 6)
          raise Error, "reversed OpenType coverage range" if last < first
          data.u16(at + 8 + index * 6) + glyph - first if glyph >= first
        else raise Error, "invalid OpenType coverage format"
        end
      end

      def class_value(data, at, glyph)
        case data.u16(at)
        when 1
          first, count = data.u16(at + 2), data.u16(at + 4)
          data.check(at + 6, count * 2)
          glyph.between?(first, first + count - 1) ? data.u16(at + 6 + (glyph - first) * 2) : 0
        when 2
          count = data.u16(at + 2)
          data.check(at + 4, count * 6)
          index = (0...count).bsearch { |i| data.u16(at + 6 + i * 6) >= glyph }
          index && data.u16(at + 4 + index * 6) <= glyph ? data.u16(at + 8 + index * 6) : 0
        else raise Error, "invalid OpenType class definition"
        end
      end

      def starts?(lookup, id) = lookup.subtables.any? { |type, at| first_coverage(type, at)&.[](id) }

      def first_coverage(type, at)
        return unless type.between?(1, 8)
        offset = 2
        if type >= @context && type <= @context + 1 && @data.u16(at) == 3
          chained = type > @context
          offset = chained ? 6 + @data.u16(at + 2) * 2 : 6
          raise Error, "empty context input" if @data.u16(at + offset - (chained ? 2 : 4)).zero?
        end
        coverage(at + @data.u16(at + offset))
      end

      def apply_step(run, step)
        lookup, items, bits = step.lookup, run.items, run.plan.bits
        run.mask, run.joiners, run.bases = step.mask, step.joiners, {}
        index = 0
        ready = ->(item) { bits[item.id][step.bit] == 1 && item.mask & step.mask != 0 && !ignored?(lookup, item) }
        if !@positioning && lookup.subtables.first&.first == 8
          (items.length - 1).downto(0) { |at| apply_lookup(run, lookup, at, 0) if ready.call(items[at]) }
        else
          while index < items.length
            run.syllable = step.within ? items[index].syllable : nil
            index = (ready.call(items[index]) && apply_lookup(run, lookup, index, 0)) || index + 1
          end
        end
      end

      # The index after the glyphs that the lookup used, or nil if it does not match.
      def apply_lookup(run, lookup, index, depth)
        raise Error, "OpenType contextual lookup recursion limit" if depth > MAX_DEPTH
        return if (run.budget -= 1).negative?
        id = run.items[index].id
        lookup.subtables.each do |type, at|
          found = first_coverage(type, at)&.[](id) or next
          ending = if type >= @context && type <= @context + 1
            contextual(run, lookup, type, at, index, depth)
          else
            @positioning ? position(run, lookup, type, at, index, found) : substitute(run, lookup, type, at, index, found)
          end
          return ending if ending
        end
        nil
      end

      def ignored?(lookup, item)
        flags = lookup.flags
        return false if flags & 0xff1e == 0
        case item.klass
        when BASE then flags & 2 != 0
        when LIGATURE then flags & 4 != 0
        when MARK
          return true if flags & IGNORE_MARKS != 0
          return lookup.mark_set[item.id].nil? if lookup.mark_set
          flags >> 8 != 0 && (@mark_classes ? @mark_classes[item.id] : 0) != flags >> 8
        else false
        end
      end

      # The next glyph in one direction that the lookup sees, if the block accepts it.
      # Invisible characters such as joiners are passed unless the font asks for them.
      def neighbor(run, lookup, index, step, context)
        items = run.items
        while (index += step) >= 0 && (item = items[index])
          next if ignored?(lookup, item)
          passable = item.ignorable && passable?(item.ignorable, run, context)
          return index if (context || item.mask & run.mask != 0) && (run.syllable.nil? || run.syllable == item.syllable) &&
            (block_given? ? yield(item.id) : !passable)
          return unless passable
        end
      end

      def passable?(kind, run, context)
        return kind != :zwj || run.joiners == 2 if @positioning
        case kind
        when :zwnj then context && run.joiners.positive?
        when :zwj then context || run.joiners == 2
        else kind != :hidden
        end
      end

      def match_input(run, lookup, index, values)
        items, positions, cursor, over_mark = run.items, [index], index, nil
        first = items[index]
        values.each do |value|
          cursor = neighbor(run, lookup, cursor, 1, false) { |id| yield value, id } or return
          item = items[cursor]
          if first.ligature.positive? && first.component.positive?
            # Marks of different ligature components stay apart, unless the lookup ignores their ligature.
            if item.ligature != first.ligature || item.component != first.component
              over_mark = over_ignored_ligature?(items, lookup, index) if over_mark.nil?
              return unless over_mark
            end
          elsif item.ligature.positive? && item.component.positive? && item.ligature != first.ligature
            return
          end
          positions << cursor
        end
        positions
      end

      def over_ignored_ligature?(items, lookup, index)
        ligature = items[index].ligature
        index -= 1 while index.positive? && items[index - 1].ligature == ligature && items[index - 1].component.positive?
        base = index.positive? && items[index - 1]
        base && base.ligature == ligature && ignored?(lookup, base)
      end

      def contextual(run, lookup, type, at, index, depth)
        back, input, ahead = matchers(type, at)
        rules(type, at, run.items[index].id).each do |before, values, after, actions|
          positions = match_input(run, lookup, index, values, &input) or next
          edge = index
          next unless before.all? { |value| edge = neighbor(run, lookup, edge, -1, true) { |id| back.call(value, id) } }
          edge = positions.last
          next unless after.all? { |value| edge = neighbor(run, lookup, edge, 1, true) { |id| ahead.call(value, id) } }
          return perform(run, positions, actions, depth)
        end
        nil
      end

      def matchers(type, at)
        (@matchers ||= {})[at] ||= case @data.u16(at)
        when 1 then Array.new(3) { ->(value, id) { value == id } }
        when 2
          offsets = type == @context ? [4, 4, 4] : [4, 6, 8]
          offsets.map do |offset|
            definition = @data.u16(at + offset)
            table = definition.zero? ? Hash.new(0) : classes(at + definition)
            ->(value, id) { table[id] == value }
          end
        when 3 then Array.new(3) { ->(value, id) { !coverage(at + value)[id].nil? } }
        else raise Error, "invalid chained context format"
        end
      end

      # The glyphs before, from the second on, and after, and the lookups of each rule for a first glyph.
      def rules(type, at, id)
        format = @data.u16(at)
        return @rules[at] ||= [rule(type, at + 2, 3)] if format == 3
        sets, key = if format == 1
          [4, coverage(at + @data.u16(at + 2))[id]]
        else
          [type == @context ? 6 : 10, classes(at + @data.u16(at + (type == @context ? 4 : 6)))[id]]
        end
        sets = list(at + sets)
        return [] if key >= sets.length || sets[key].zero?
        set = at + sets[key]
        @rules[set] ||= list(set).map { |offset| rule(type, set + offset, format) }
      end

      def rule(type, cursor, format)
        read = lambda do |count|
          values = words(cursor, count)
          cursor += count * 2
          values
        end
        omitted = format == 3 ? 0 : 1
        if type == @context
          count, actions = read.call(2)
          raise Error, "empty context input" if count.zero?
          sequences = [[], read.call(count - omitted), []]
        else
          sequences = Array.new(3) do |part|
            count = read.call(1).first
            raise Error, "empty context input" if part == 1 && count.zero?
            read.call(part == 1 ? count - omitted : count)
          end
          actions = read.call(1).first
        end
        sequences[1] = sequences[1].drop(1) if format == 3
        [*sequences, read.call(actions * 2).each_slice(2).to_a]
      end

      # Sequence numbers refer to the matched glyphs as earlier lookups of the rule left them.
      def perform(run, positions, actions, depth)
        finish = positions.last + 1
        actions.each do |sequence, index|
          nested = lookup(index)
          at = positions[sequence]
          next unless at && at < run.items.length
          length = run.items.length
          next unless apply_lookup(run, nested, at, depth + 1)
          delta = run.items.length - length
          next if delta.zero?
          finish += delta
          if finish < at
            delta += at - finish
            finish = at
          end
          rest = positions.drop(sequence + 1)
          rest = delta.positive? ? Array.new(delta) { |i| at + 1 - delta + i } + rest : rest.drop(-delta)
          positions = positions.take(sequence + 1) + rest.map { |position| position + delta }
        end
        finish
      end

      def substitute(run, lookup, type, at, index, found)
        items = run.items
        item = items[index]
        format = @data.u16(at)
        case type
        when 1
          id = case format
          when 1 then (item.id + @data.i16(at + 4)) & 0xffff
          when 2 then list(at + 4)[found] or raise Error, "OpenType substitute coverage exceeds array"
          else raise Error, "invalid single substitution format"
          end
          replace(run, item, id)
        when 2, 3
          raise Error, "invalid multiple substitution format" unless format == 1
          set = list(at + 4)[found] or return
          ids = list(at + set)
          return multiply(run, index, ids) if type == 2
          return if ids.empty?
          replace(run, item, ids.first)
        when 4
          raise Error, "invalid ligature substitution format" unless format == 1
          return ligate(run, lookup, at, index, found)
        when 8
          raise Error, "invalid reverse substitution format" unless format == 1
          return reverse_chain(run, lookup, at, index, found)
        end
        index + 1
      end

      def replace(run, item, id, klass = nil)
        item.id, item.substituted, item.changed, item.ignorable = id, true, true, nil
        item.klass = @glyph_classes ? @glyph_classes[id] : klass || item.klass
        run.needed |= run.plan.bits[id]
      end

      def multiply(run, index, ids)
        items = run.items
        item = items[index]
        if ids.length == 1
          replace(run, item, ids.first)
        elsif ids.empty?
          items.delete_at(index)
          other = index.positive? ? items[index - 1] : items[index]
          other.start, other.finish = [other.start, item.start].min, [other.finish, item.finish].max if other
        else
          parts = ids.each_with_index.map do |id, component|
            part = item.dup
            part.attach(0, component) if item.ligature.zero?
            replace(run, part, id, item.klass == LIGATURE ? BASE : nil)
            part.multiplied = true
            part
          end
          items[index, 1] = parts
        end
        index + ids.length
      end

      def ligate(run, lookup, at, index, found)
        set = list(at + 4)[found]
        return if set.nil? || set.zero?
        list(at + set).each do |offset|
          ligature = at + set + offset
          id, count = @data.u16(ligature), @data.u16(ligature + 2)
          raise Error, "empty OpenType ligature" if count.zero?
          expected = @lists[ligature] ||= words(ligature + 4, count - 1).freeze
          positions = match_input(run, lookup, index, expected) { |value, other| value == other } or next
          join(run, positions, id)
          return positions.last - positions.length + 2
        end
        nil
      end

      def join(run, positions, id)
        items, first = run.items, run.items[positions.first]
        return replace(run, first, id) if positions.length == 1
        parts = positions.map { |position| items[position] }
        start, finish = parts.map(&:start).min, parts.map(&:finish).max
        marks = parts.drop(1).all? { |part| part.klass == MARK }
        plain = !(marks && [BASE, MARK].include?(first.klass))
        whole_mark = marks && first.klass == MARK
        number = plain ? run.ligatures += 1 : 0
        last_ligature, last_count = first.ligature, first.components
        before = 0
        # The glyphs of a character that the font split count as one component.
        counts = parts.each_with_index.map { |part, i| i.positive? && part.multiplied && part.component.positive? ? 0 : part.components }
        # Marks between the parts now belong to a component of the new ligature.
        positions.each_cons(2).with_index do |(from, to), part|
          last_ligature, last_count = parts[part].ligature, counts[part]
          (from + 1...to).each do |position|
            mark = items[position]
            mark.start, mark.finish = [mark.start, start].min, [mark.finish, finish].max
            next unless plain
            own = mark.component.zero? ? last_count : mark.component
            mark.attach(number, before + [own, last_count].min)
          end
          before += last_count
        end
        last_ligature, last_count = parts.last.ligature, counts.last
        unless whole_mark || last_ligature.zero?
          position = positions.last
          while (mark = items[position += 1]) && mark.ligature == last_ligature && mark.component.positive?
            mark.attach(number, before + [mark.component, last_count].min)
          end
        end
        if plain
          first.ligature, first.component, first.components = number, 0, counts.sum
        end
        first.start, first.finish, first.ligated, first.multiplied = start, finish, true, false
        replace(run, first, id, plain ? LIGATURE : nil)
        positions.drop(1).reverse_each { |position| items.delete_at(position) }
      end

      def reverse_chain(run, lookup, at, index, found)
        back = list(at + 4)
        ahead = list(at + 6 + back.length * 2)
        ids = list(at + 8 + (back.length + ahead.length) * 2)
        edge = index
        return unless back.all? { |value| edge = neighbor(run, lookup, edge, -1, true) { |id| coverage(at + value)[id] } }
        edge = index
        return unless ahead.all? { |value| edge = neighbor(run, lookup, edge, 1, true) { |id| coverage(at + value)[id] } }
        replace(run, run.items[index], ids[found]) if ids[found]
        index + 1
      end

      def position(run, lookup, type, at, index, found)
        case type
        when 1 then adjust_single(run, at, index, found)
        when 2 then adjust_pair(run, lookup, at, index, found)
        when 3 then connect(run, lookup, at, index, found)
        when 4 then attach_to_base(run, at, index, found)
        when 5 then attach_to_ligature(run, at, index, found)
        when 6 then attach_to_mark(run, lookup, at, index, found)
        end
      end

      def value_size(format)
        raise Error, "reserved OpenType value format" unless (format & 0xff00).zero?
        format.digits(2).sum * 2
      end

      # Horizontal text has no use for the vertical advance.
      def adjust(run, item, format, at, parent)
        8.times do |bit|
          next if format[bit].zero?
          raw = bit < 4 ? @data.i16(at) : @data.u16(at)
          at += 2
          next if raw.zero?
          value = bit < 4 ? raw * run.factor : device_delta(run, parent + raw)
          case bit & 3
          when 0 then item.x += value
          when 1 then item.y += value
          when 2 then item.advance += value
          end
        end
      end

      def adjust_single(run, at, index, found)
        kind, format = @data.u16(at), @data.u16(at + 4)
        size = value_size(format)
        case kind
        when 1 then adjust(run, run.items[index], format, at + 6, at)
        when 2
          raise Error, "OpenType value coverage exceeds array" if found >= @data.u16(at + 6)
          adjust(run, run.items[index], format, at + 8 + found * size, at)
        else raise Error, "invalid single positioning format"
        end
        index + 1
      end

      def adjust_pair(run, lookup, at, index, found)
        following = neighbor(run, lookup, index, 1, false) or return
        left, right = run.items[index], run.items[following]
        format, first_format, second_format = @data.u16(at), @data.u16(at + 4), @data.u16(at + 6)
        first_size = value_size(first_format)
        stride = first_size + value_size(second_format)
        if format == 1
          set = list(at + 8)[found] or return
          parent = at + set
          count = @data.u16(parent)
          @data.check(parent + 2, count * (stride + 2))
          pair = (0...count).bsearch { |i| @data.u16(parent + 2 + i * (stride + 2)) >= right.id }
          return unless pair && @data.u16(parent + 2 + pair * (stride + 2)) == right.id
          record = parent + 4 + pair * (stride + 2)
        elsif format == 2
          parent = at
          class1, class2 = classes(at + @data.u16(at + 8))[left.id], classes(at + @data.u16(at + 10))[right.id]
          count1, count2 = @data.u16(at + 12), @data.u16(at + 14)
          @data.check(at + 16, count1 * count2 * stride)
          raise Error, "OpenType pair class exceeds matrix" unless class1 < count1 && class2 < count2
          record = at + 16 + (class1 * count2 + class2) * stride
        else raise Error, "invalid pair positioning format"
        end
        adjust(run, left, first_format, record, parent)
        adjust(run, right, second_format, record + first_size, parent)
        second_format.zero? ? following : following + 1
      end

      def anchor(run, at)
        format, x, y = @data.u16(at), @data.i16(at + 2) * run.factor, @data.i16(at + 4) * run.factor
        if format == 3
          x_device, y_device = @data.u16(at + 6), @data.u16(at + 8)
          x += device_delta(run, at + x_device) unless x_device.zero?
          y += device_delta(run, at + y_device) unless y_device.zero?
        end
        [x, y]
      end

      # Joins the exit point of the glyph before to the entry point of this one, as in Nastaliq.
      def connect(run, lookup, at, index, found)
        items, run.heights = run.items, {}
        entry = @data.u16(at + 6 + found * 4)
        return if entry.zero?
        before = neighbor(run, lookup, index, -1, false) or return
        exit_index = coverage(at + @data.u16(at + 2))[items[before].id] or return
        exit = @data.u16(at + 8 + exit_index * 4)
        return if exit.zero?
        exit_x, exit_y = anchor(run, at + exit)
        entry_x, entry_y = anchor(run, at + entry)
        previous, current = items[before], items[index]
        if run.rtl
          shift = exit_x + previous.x
          previous.advance -= shift
          previous.x -= shift
          current.advance = entry_x + current.x
        else
          previous.advance = exit_x + previous.x
          shift = entry_x + current.x
          current.advance -= shift
          current.x -= shift
        end
        child, parent, y = before, index, entry_y - exit_y
        child, parent, y = parent, child, -y if lookup.flags & 1 == 0
        reverse_connection(items, child, parent)
        items[child].parent, items[child].cursive, items[child].y = parent, true, y
        items[parent].parent, items[parent].y = nil, 0.0 if items[parent].parent == child
        index + 1
      end

      # The tree of connected glyphs hangs from its new root.
      def reverse_connection(items, child, root)
        item, y = items[child], items[child].y
        parent = item.cursive && item.parent
        item.parent = nil if parent
        while parent && parent != root
          item = items[parent]
          following, next_y = item.cursive && item.parent, item.y
          item.parent, item.cursive, item.y = child, true, -y
          child, parent, y = parent, following, next_y
        end
      end

      ATTACHABLE = Lookup.new(0, IGNORE_MARKS, [], nil).freeze
      private_constant :ATTACHABLE

      # Marks in a row share the search for their base.
      def base_before(run, index)
        at = index - 1
        at -= 1 while at >= 0 && (mark = run.items[at].klass == MARK) && !run.bases.key?(at)
        run.bases[index] = mark && at >= 0 ? run.bases[at] : neighbor(run, ATTACHABLE, at + 1, -1, false)
      end

      def attach_to_base(run, at, index, found)
        items = run.items
        bases = coverage(at + @data.u16(at + 4))
        base = index
        begin
          base = base_before(run, base) or return
        end until bases[items[base].id] || first_part?(items, base)
        row = bases[items[base].id] or return
        attach(run, at, index, found, base, at + @data.u16(at + 10), row)
      end

      # Marks go to the first glyph of a character that the font split.
      def first_part?(items, index)
        item, before = items[index], index.positive? && items[index - 1]
        !item.multiplied || item.component.zero? || !before || before.klass == MARK || !before.multiplied ||
          before.ligature != item.ligature || before.component + 1 != item.component
      end

      def attach_to_ligature(run, at, index, found)
        items, ligatures = run.items, coverage(at + @data.u16(at + 4))
        base = index
        begin
          base = base_before(run, base) or return
        end until ligatures[items[base].id] || !items[base].multiplied || items[base].component.zero?
        row = ligatures[items[base].id] or return
        array = at + @data.u16(at + 10)
        offset = list(array)[row] or return
        count = @data.u16(array + offset)
        return if count.zero?
        mark, ligature = items[index], items[base]
        same = mark.ligature.positive? && mark.ligature == ligature.ligature && mark.component.positive?
        attach(run, at, index, found, base, array + offset, same ? [mark.component, count].min - 1 : count - 1)
      end

      def attach_to_mark(run, lookup, at, index, found)
        items = run.items
        # The mark before must be a mark, so flags that hide glyph classes do not count.
        visible = Lookup.new(0, lookup.flags & ~0xe, [], lookup.mark_set)
        base = neighbor(run, visible, index, -1, false) or return
        mark, other = items[index], items[base]
        return unless other.klass == MARK
        related = if mark.ligature == other.ligature
          mark.ligature.zero? || mark.component == other.component
        else
          (mark.ligature.positive? && mark.component.zero?) || (other.ligature.positive? && other.component.zero?)
        end
        row = related && coverage(at + @data.u16(at + 4))[other.id] or return
        attach(run, at, index, found, base, at + @data.u16(at + 10), row)
      end

      def attach(run, at, index, found, base, matrix, row)
        marks, columns = at + @data.u16(at + 8), @data.u16(at + 6)
        raise Error, "OpenType mark coverage exceeds array" if found >= @data.u16(marks)
        column = @data.u16(marks + 2 + found * 4)
        raise Error, "OpenType mark class exceeds matrix" if column >= columns || row >= @data.u16(matrix)
        target = @data.u16(matrix + 2 + (row * columns + column) * 2)
        return if target.zero?
        x, y = anchor(run, matrix + target)
        mark_x, mark_y = anchor(run, marks + @data.u16(marks + 4 + found * 4))
        item, y = run.items[index], y - mark_y + height(run, base)
        run.heights = {} if item.cursive
        item.x, item.y, item.parent, item.cursive = x - mark_x, y, base, false
        index + 1
      end

      # Later connections do not move the marks of a glyph up or down.
      def height(run, index)
        items, heights, chain = run.items, run.heights, []
        while (item = items[index]).cursive && item.parent && !heights.key?(index) && chain.length < items.length
          chain << index
          index = item.parent
        end
        chain.reverse.inject(heights[index] || item.y) { |y, child| heights[child] = y + items[child].y }
      end

      def device_delta(run, at)
        first, last, format = @data.u16(at), @data.u16(at + 2), @data.u16(at + 4)
        return variation_delta(first, last) * run.factor if format == 0x8000
        raise Error, "unsupported OpenType device delta format" unless (1..3).cover?(format)
        raise Error, "reversed device ppem range" if last < first
        bits = 1 << format
        @data.check(at + 6, ((last - first + 1) * bits + 15) / 16 * 2)
        ppem = run.size.round
        return 0 unless ppem.between?(first, last)
        index, mask = ppem - first, (1 << bits) - 1
        value = (@data.u16(at + 6 + index * bits / 16 * 2) >> (16 - bits - index * bits % 16)) & mask
        value >= 1 << (bits - 1) ? value - (1 << bits) : value
      end

      def variation_delta(outer, inner)
        @variation_store = variation_store if @variation_store.nil?
        @variation_store ? @variation_store.delta(outer, inner) : 0
      end

      def variation_store
        return false unless @gdef && @gdef.u16(2) >= 3 && @font.respond_to?(:normalized_coordinates)
        coordinates, at = @font.normalized_coordinates, @gdef.u32(14)
        !at.zero? && coordinates.any?(&:nonzero?) && Alhena::VariationStore.new(@gdef, at, coordinates)
      end
    end
  end
end

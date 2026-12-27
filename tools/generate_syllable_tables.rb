# frozen_string_literal: true

# Regenerate with: ruby tools/generate_syllable_tables.rb
# Sources and terms: https://www.unicode.org/Public/18.0.0/ucd/
# and https://github.com/harfbuzz/harfbuzz/tree/main/src/ms-use (MIT License, Microsoft Corporation)
require "net/http"
require "uri"

version = "18.0.0"
fetch = ->(url) { Net::HTTP.get_response(URI(url)).then { |response| response.is_a?(Net::HTTPSuccess) ? response.body.force_encoding("UTF-8") : abort("#{url}: #{response.code}") } }
ucd = ->(path) { fetch.call("https://www.unicode.org/Public/#{version}/ucd/#{path}") }
extra = ->(path) { fetch.call("https://raw.githubusercontent.com/harfbuzz/harfbuzz/main/src/ms-use/#{path}") }
values = lambda do |source, column = 1, only: nil|
  source.each_line.with_object({}) do |line, result|
    fields = line.sub(/#.*/m, "").split(";").map { |field| field.gsub(/\A[[:space:]]+|[[:space:]]+\z/, "") }
    next if fields.length < 2 || (only && fields[column] != only)
    first, last = fields[0].split("..").map { |code| code.to_i(16) }
    (first..(last || first)).each { |code| result[code] = fields[column] }
  end
end

syllabic = values.call(ucd.call("IndicSyllabicCategory.txt"))
positional = values.call(ucd.call("IndicPositionalCategory.txt"))
joining = values.call(ucd.call("ArabicShaping.txt"), 2)
ignorable = values.call(ucd.call("DerivedCoreProperties.txt"), only: "Default_Ignorable_Code_Point")
general = values.call(ucd.call("extracted/DerivedGeneralCategory.txt"))
blocks = values.call(ucd.call("Blocks.txt"))
scripts = values.call(ucd.call("Scripts.txt"))

# The rules of the Universal Shaping Engine
# https://learn.microsoft.com/typography/script-development/use
def universal_class(code, kind, ignorable, general, joining)
  mark = %w[Mc Me Mn].include?(general)
  return :GB if kind == "Consonant_Placeholder" || [0x2015, 0x2022, *0x25FB..0x25FE].include?(code)
  return :N if kind == "Brahmi_Joining_Number"
  return :B if %w[Number Consonant Consonant_Head_Letter Tone_Letter Vowel_Independent].include?(kind) ||
    (%w[C D L R].include?(joining) && kind != "Joiner") ||
    (general == "Lo" && %w[Avagraha Bindu Consonant_Final Consonant_Medial Consonant_Subjoined Vowel Vowel_Dependent].include?(kind))
  return :CGJ if kind == "Joiner" || (ignorable && mark)
  case kind
  when "Consonant_Final", "Consonant_Succeeding_Repha" then :F
  when "Syllable_Modifier" then :FM
  when "Consonant_Medial", "Consonant_Initial_Postfixed" then :M
  when "Nukta", "Gemination_Mark", "Consonant_Killer" then :CM
  when "Consonant_Subjoined" then :SUB
  when "Consonant_With_Stacker" then :CS
  when "Virama" then code == 0x0DCA ? :HVM : :H
  when "Number_Joiner" then :HN
  when "Invisible_Stacker" then code == 0x1A60 ? :Sk : :IS
  when "Hieroglyph" then :G
  when "Hieroglyph_Joiner" then :J
  when "Hieroglyph_Mirror" then :HR
  when "Hieroglyph_Modifier" then :HM
  when "Hieroglyph_Mark_Begin", "Hieroglyph_Segment_Begin" then :SB
  when "Hieroglyph_Mark_End", "Hieroglyph_Segment_End" then :SE
  when "Non_Joiner" then :ZWNJ
  when "Reordering_Killer" then :RK
  when "Consonant_Preceding_Repha", "Consonant_Prefixed" then :R
  when "Symbol_Modifier" then :SM
  when "Pure_Killer", "Vowel", "Vowel_Dependent" then :V
  when "Tone_Mark", "Cantillation_Mark", "Register_Shifter", "Visarga", "Bindu" then :VM
  else
    if general == "Zs" then :SP
    elsif (ignorable && ![0x115F, 0x1160, 0x3164, 0xFFA0, *0x1BCA0..0x1BCA3].include?(code)) || general == "Cn" then :WJ
    else :O
    end
  end
end

PLACES = {
  F: {Abv: %w[Top], Blw: %w[Bottom], Pst: %w[Right]},
  M: {Abv: %w[Top], Blw: %w[Bottom Bottom_And_Left Bottom_And_Right], Pst: %w[Right], Pre: %w[Left Top_And_Bottom_And_Left]},
  CM: {Abv: %w[Top], Blw: %w[Bottom Overstruck]},
  V: {Abv: %w[Top Top_And_Bottom Top_And_Bottom_And_Right Top_And_Right], Blw: %w[Bottom Overstruck Bottom_And_Right],
    Pst: %w[Right], Pre: %w[Left Top_And_Left Top_And_Left_And_Right Left_And_Right]},
  VM: {Abv: %w[Top], Blw: %w[Bottom Overstruck], Pst: %w[Right], Pre: %w[Left]},
  SM: {Abv: %w[Top], Blw: %w[Bottom]},
  FM: {Abv: %w[Top], Blw: %w[Bottom], Pst: %w[Not_Applicable]}
}.freeze

kinds = syllabic.merge(values.call(extra.call("IndicSyllabicCategory-Additional.txt")).transform_values { |kind| kind == "Consonant_Final_Modifier" ? "Syllable_Modifier" : kind })
places = positional.merge(values.call(extra.call("IndicPositionalCategory-Additional.txt")).transform_values { |place| place == "NA" ? "Not_Applicable" : place })
codes = kinds.keys | places.keys | joining.keys | ignorable.keys | general.select { |_, value| value == "Zs" }.keys | [0x2015, 0x2022, *0x25FB..0x25FE]
universal = codes.sort.filter_map do |code|
  next if %w[Arabic Lao Samaritan Syriac Thai].include?(scripts[code])
  kind = kinds[code]
  kind = "Cantillation_Mark" if code.between?(0x1CE2, 0x1CE8)
  kind = "Vowel_Dependent" if code.between?(0x0F18, 0x0F19) || code.between?(0x0F3E, 0x0F3F)
  kind = "Tone_Mark" if code == 0x1CED
  name = universal_class(code, kind, ignorable.key?(code), general.fetch(code, "Cn"), joining[code])
  place = [0x11302, 0x11303, 0x114C1].include?(code) ? "Top" : places.fetch(code, "Not_Applicable")
  if PLACES.key?(name)
    suffix = PLACES[name].find { |_, all| all.include?(place) }&.first or abort format("U+%04X has no position: %s %s", code, name, place)
    name = :"#{name}#{suffix}"
  end
  [code, name] unless name == :O
end

# The rules for the scripts that are older than that engine
# https://learn.microsoft.com/typography/script-development/devanagari
BLOCKS = ["Basic Latin", "Latin-1 Supplement", "Devanagari", "Bengali", "Gurmukhi", "Gujarati", "Oriya", "Tamil", "Telugu", "Kannada",
  "Malayalam", "Myanmar", "Khmer", "Vedic Extensions", "General Punctuation", "Superscripts and Subscripts", "Devanagari Extended",
  "Myanmar Extended-A", "Myanmar Extended-B", "Myanmar Extended-C", "Devanagari Extended-A", "Bengali Supplement"].freeze
CATEGORIES = {
  "Avagraha" => :Symbol, "Bindu" => :SM, "Brahmi_Joining_Number" => :PLACEHOLDER, "Cantillation_Mark" => :A, "Consonant" => :C,
  "Consonant_Dead" => :C, "Consonant_Final" => :CM, "Consonant_Head_Letter" => :C, "Consonant_Initial_Postfixed" => :C,
  "Consonant_Killer" => :M, "Consonant_Medial" => :CM, "Consonant_Placeholder" => :PLACEHOLDER, "Consonant_Preceding_Repha" => :Repha,
  "Consonant_Subjoined" => :CM, "Consonant_Succeeding_Repha" => :CM, "Consonant_With_Stacker" => :CS, "Gemination_Mark" => :SM,
  "Invisible_Stacker" => :H, "Joiner" => :ZWJ, "Non_Joiner" => :ZWNJ, "Nukta" => :N, "Number" => :PLACEHOLDER,
  "Number_Joiner" => :PLACEHOLDER, "Pure_Killer" => :M, "Register_Shifter" => :RS, "Syllable_Modifier" => :SM, "Tone_Mark" => :N,
  "Virama" => :H, "Visarga" => :SM, "Vowel" => :V, "Vowel_Dependent" => :M, "Vowel_Independent" => :V
}.freeze
SIDES = {
  "Left" => :left, "Top" => :top, "Bottom" => :bottom, "Right" => :right, "Bottom_And_Right" => :right, "Left_And_Right" => :right,
  "Top_And_Bottom" => :bottom, "Top_And_Bottom_And_Left" => :bottom, "Top_And_Bottom_And_Right" => :right, "Top_And_Left" => :top,
  "Top_And_Left_And_Right" => :right, "Top_And_Right" => :right
}.freeze
OVERRIDES = {
  VS: [*0xFE00..0xFE0F], PLACEHOLDER: [0x2015, 0x2022, *0x25FB..0x25FE, 0x09FC, 0x0C80, 0x0D04, 0x17D9, 0x104A], DOTTEDCIRCLE: [0x25CC],
  Ra: [0x0930, 0x09B0, 0x09F0, 0x0A30, 0x0AB0, 0x0B30, 0x0BB0, 0x0C30, 0x0CB0, 0x0D30, 0x179A, 0x1004, 0x101B, 0x105A],
  SM: [0x0953, 0x0954, 0x11301, 0x11302, 0x11303, 0x1038, *0x1087..0x108D, 0x108F, *0x109A..0x109C], MPst: [0x0A40],
  C: [0x0A72, 0x0A73, 0x104E], A: [*0x1CE2..0x1CE8, 0x1CED, 0x1032, 0x1036],
  Symbol: [*0xA8F2..0xA8F7, *0x1CE9..0x1CEC, *0x1CEE..0x1CF1], M: [0x0A51], N: [0x1133B, 0x1133C, 0x0AFB, 0x0B55],
  Robatic: [0x17CC, 0x17C9, 0x17CA], Xgroup: [0x17C6, 0x17CB, *0x17CD..0x17D1], Ygroup: [0x17C7, 0x17C8, 0x17DD, 0x17D3],
  As: [0x103A], MH: [0x103E], ML: [0x1060], MR: [0x103C], MW: [0x103D, 0x1082], MY: [0x103B, 0x105E, 0x105F],
  PT: [0x1063, 0x1064, *0x1069..0x106D, 0xAA7B]
}.flat_map { |name, all| all.map { |code| [code, name] } }.to_h.freeze
MATRAS = {
  "Devanagari" => %i[AFTER_SUB AFTER_SUB AFTER_SUB], "Bengali" => %i[AFTER_POST AFTER_SUB AFTER_SUB],
  "Gurmukhi" => %i[AFTER_POST AFTER_POST AFTER_POST], "Gujarati" => %i[AFTER_POST AFTER_SUB AFTER_POST],
  "Oriya" => %i[AFTER_POST AFTER_MAIN AFTER_SUB], "Tamil" => %i[AFTER_POST AFTER_SUB AFTER_POST],
  "Telugu" => %i[BEFORE_SUB BEFORE_SUB BEFORE_SUB], "Kannada" => %i[BEFORE_SUB BEFORE_SUB BEFORE_SUB],
  "Malayalam" => %i[AFTER_POST AFTER_SUB AFTER_POST]
}.freeze

codes = (syllabic.keys | positional.keys | OVERRIDES.keys).select { |code| OVERRIDES.key?(code) || BLOCKS.include?(blocks[code]) || [0xA0, 0x25CC].include?(code) }
indic = codes.sort.filter_map do |code|
  place = positional.fetch(code, "Not_Applicable")
  category = CATEGORIES.fetch(syllabic[code], :X)
  category = :SMPst if category == :SM && place == "Not_Applicable"
  category = OVERRIDES.fetch(code, category)
  side, block = SIDES[place], blocks[code]
  position = case category
  when :C, :CS, :Ra, :CM, :V, :PLACEHOLDER, :DOTTEDCIRCLE then :BASE_C
  when :M, :MPst
    if block.start_with?("Khmer", "Myanmar")
      category = {left: :VPre, top: :VAbv, bottom: :VBlw, right: :VPst}.fetch(side)
      :END
    elsif code == 0x0A51 then :AFTER_POST
    elsif side == :left then :PRE_M
    else
      last = (block == "Telugu" && code > 0x0C42) || (block == "Kannada" && code.between?(0x0CC3, 0x0CD6))
      side == :right && last ? :AFTER_SUB : MATRAS.fetch(block, %i[AFTER_SUB] * 3)[%i[right top bottom].index(side)]
    end
  when :SM, :SMPst, :A, :Symbol then :SMVD
  when :RS, :H then {left: :PRE_C, top: :ABOVE_C, bottom: :BELOW_C, right: :POST_C}.fetch(side, :END)
  else :END
  end
  position = :BEFORE_SUB if code == 0x0B01
  [code, category, position] unless category == :X
end

ranges = lambda do |entries|
  entries.chunk_while { |before, after| after[0] == before[0] + 1 && after.drop(1) == before.drop(1) }
    .map { |run| [run.first[0], run.last[0], *run.first.drop(1)] }
end
invalid = extra.call("IndicShapingInvalidCluster.txt").each_line.filter_map do |line|
  sequence = line.sub(/#.*/m, "").delete(";").split.map { |code| code.to_i(16) }
  sequence.pack("U*") if sequence.length > 1
end
File.write(File.expand_path("../lib/zaniah/unicode/syllable_data.rb", __dir__), <<~RUBY)
  # frozen_string_literal: true
  # Generated from Unicode #{version} UCD; do not edit by hand.
  # https://www.unicode.org/terms_of_use.html
  # Corrections and invalid sequences: Copyright (c) Microsoft Corporation, MIT License.
  module Zaniah::Unicode::SyllableData
    UNIVERSAL = #{ranges.call(universal).inspect}.freeze
    INDIC = #{ranges.call(indic).inspect}.freeze
    INVALID = #{invalid.map { |text| text.each_char.map { |character| format("\\u{%X}", character.ord) }.join }.then { |all| "[#{all.map { |text| "\"#{text}\"" }.join(", ")}]" }}.freeze
  end
RUBY
puts "Unicode #{version}: #{universal.length} universal, #{indic.length} Indic, #{invalid.length} invalid sequences"

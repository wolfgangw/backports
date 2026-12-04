# frozen_string_literal: true

module DcpInspect
  module Inspection
    # SMPTE ST 429-17:2017 XML Constraints. These are properties of the
    # serialized bytes (encoding, prolog, BOM, DOCTYPE, CDATA, prefixes), so
    # neither the parsed document nor schema validation can show them.
    module XmlConstraints
      STANDARD = 'SMPTE ST 429-17:2017'
      BOM = "\uFEFF"
      PROLOG = { 'version' => ['1.0'], 'encoding' => ['UTF-8'], 'standalone' => ['no', nil] }.freeze
      PROHIBITED = ['!DOCTYPE', '!ELEMENT', '!ATTLIST', '![CDATA['].freeze

      module_function

      # SMPTE ST 429-2:2023 6.3 requires ST 428-7, 429-7, 429-8, 429-10 and
      # 429-12 XML documents in a DCP to comply with ST 429-17. It does not
      # list the ST 429-9 AssetMap, and Interop is not bound by either. Pass
      # normative false for those: "shall" findings are then hints as well.
      def findings(data, normative)
        shall = normative ? :error : :hint
        text = data.dup.force_encoding(Encoding::UTF_8)
        # 4.1. The remaining constraints are only meaningful for UTF-8 text.
        return [[shall, "Not valid UTF-8 (#{STANDARD} 4.1)"]] unless text.valid_encoding?

        findings = []
        body = text.delete_prefix(BOM)
        # 4.2
        if (declaration = body[/\A<\?xml\s.*?\?>/m])
          PROLOG.each do |name, allowed|
            value = declaration[/\s#{name}\s*=\s*["']([^"']*)["']/, 1]
            next if allowed.include?(value)
            findings << [shall, "XML prolog #{name} is #{value ? value.inspect : 'absent'}; expected #{allowed.first.inspect} (#{STANDARD} 4.2)"]
          end
        else
          findings << [shall, "XML prolog is missing (#{STANDARD} 4.2)"]
        end
        # 4.3
        findings << [:hint, "Byte Order Mark present (#{STANDARD} 4.3)"] if text.start_with?(BOM)
        findings << [:hint, "Document does not start with '<' (#{STANDARD} 4.3)"] unless body.start_with?('<')
        findings << [:hint, "Document does not end with one LF or CR LF directly after the final '>' (#{STANDARD} 4.3)"] unless body.match?(/>\r?\n\z/)
        # 4.4. Comments may legitimately mention these.
        markup = body.gsub(/<!--.*?-->/m, '')
        prohibited = PROHIBITED.select { |name| markup.include?("<#{name}") }
        findings << [shall, "Prohibited #{prohibited.join(', ')} present (#{STANDARD} 4.4)"] if prohibited.any?
        # 4.5. The first tag that is neither declaration nor instruction is the top level element.
        root = markup[/<([^\s!?\/>]+)/, 1]
        findings << [:hint, "Top level element #{root} uses a namespace prefix (#{STANDARD} 4.5)"] if root&.include?(':')
        findings
      end
    end
  end
end

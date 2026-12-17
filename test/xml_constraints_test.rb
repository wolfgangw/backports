# frozen_string_literal: true
require 'minitest/autorun'
require_relative 'support/inspection_fixture'

class XmlConstraintsTest < Minitest::Test
  include InspectionFixture
  Constraints = DcpInspect::Inspection::XmlConstraints
  UTF16 = %(<?xml version="1.0" encoding="UTF-16"?>\n<DCSubtitle/>)

  def check(data, profile = :smpte)
    Constraints.findings(data.b, Nokogiri::XML(data.b), profile)
  end

  def assert_finding(severity, pattern, data, profile = :smpte)
    found = check(data, profile)
    assert found.any? { |level, message| level == severity && message.match?(pattern) }, "#{data.inspect} (#{profile}): #{found.inspect}"
  end

  def encoded(text, encoding = Encoding::UTF_16LE, bom: true)
    "#{"\uFEFF" if bom}#{text}".encode(encoding)
  end

  def test_compliant_documents_have_no_findings
    ['', ' standalone="no"'].product(%i[smpte assetmap interop cinecanvas]).each do |standalone, profile|
      assert_empty check(%(<?xml version="1.0" encoding="UTF-8"#{standalone}?>\n<a xmlns="urn:x">é</a>), profile)
    end
    ['', "\n", "\r\n", "\n\n"].each { |ending| assert_empty check("#{XML_PROLOG}<a/>#{ending}") }
  end

  def test_encoding_is_detected_from_the_bytes
    assert_equal ['UTF-8', nil], Constraints.detect('<a/>'.b).first(2)
    assert_equal ['UTF-8', nil], Constraints.detect(" \n<a/>".b).first(2)
    assert_equal ['UTF-8', 'UTF-8'], Constraints.detect("\uFEFF<a/>".b).first(2)
    [Encoding::UTF_16LE, Encoding::UTF_16BE, Encoding::UTF_32LE, Encoding::UTF_32BE].each do |encoding|
      assert_equal [encoding.name, encoding.name], Constraints.detect(encoded('<a/>', encoding).b).first(2)
      assert_equal [encoding.name, nil], Constraints.detect(encoded('<a/>', encoding, bom: false).b).first(2)
    end
    ['', '<', "\x00\x00<a/>", 'plain text', "\xFF\xFEplain"].each do |data|
      assert_nil Constraints.detect(data.b).first, data.inspect
    end
    assert_finding :hint, /could not be determined.*assuming UTF-8/, 'plain text'
  end

  def test_utf8_is_required_outside_cinecanvas
    %i[smpte assetmap interop].each do |profile|
      assert_finding :error, /Encoded as UTF-16LE; UTF-8 is required/, encoded(UTF16), profile
      assert_equal 1, check(encoded(UTF16), profile).size
      assert_finding :error, /Not valid UTF-8 at byte offset #{XML_PROLOG.bytesize + 3}: E9/, "#{XML_PROLOG}<a>\xE9</a>\n", profile
    end
  end

  def test_declaration_guidance_depends_on_document_type
    {
      '<a/>' => /XML declaration is missing/,
      ' <a/>' => /XML declaration is missing/,
      %(<?xml-stylesheet href="a.xsl"?>\n<a/>) => /XML declaration is missing/,
      %(<?xml version="1.0"?>\n<a/>) => /XML declaration has no encoding/,
      %(<?xml version="1.0" encoding="utf-8"?>\n<a/>) => /not upper case/
    }.each do |data, pattern|
      %i[smpte cinecanvas].each { |profile| assert_finding :hint, pattern, data, profile }
      %i[assetmap interop].each { |profile| assert_empty check(data, profile) }
    end
  end

  def test_declaration_must_agree_with_the_content_for_all_profiles
    data = %(<?xml version="1.0" encoding="ISO-8859-1"?>\n<a/>)
    Constraints::PROFILES.each_key do |profile|
      assert_finding :error, /encoding is "ISO-8859-1", the content is UTF-8/, data, profile
    end
  end

  def test_version_other_than_1_0_is_an_error_for_every_profile
    %i[smpte assetmap interop cinecanvas].each do |profile|
      assert_finding :error, /version "1.1"/, %(<?xml version="1.1" encoding="UTF-8"?>\n<a/>), profile
    end
  end

  def test_modern_smpte_guidance_is_scoped_to_cpl_pkl_and_timed_text
    {
      "#{XML_PROLOG}<!DOCTYPE a [<!ELEMENT a (#PCDATA)><!ATTLIST a b CDATA #IMPLIED>]>\n<a/>" => /Prohibited DOCTYPE, ELEMENT, ATTLIST present/,
      "#{XML_PROLOG}<a><![CDATA[x]]></a>" => /Prohibited CDATA present/,
      %(<?xml version="1.0" encoding="UTF-8" standalone="yes"?><a/>) => /standalone="yes"/,
      "\uFEFF#{XML_PROLOG}<a/>" => /Byte Order Mark/,
      %(#{XML_PROLOG}<p:a xmlns:p="urn:x"/>) => /: 1, first p:a /,
      %(#{XML_PROLOG}<root xmlns="urn:a" xmlns:a="urn:a"><a:child/></root>) => /: 1, first a:child /
    }.each do |data, pattern|
      assert_finding :hint, pattern, data, :smpte
      %i[assetmap interop cinecanvas].each { |profile| assert_empty check(data, profile) }
    end
  end

  def test_markup_is_judged_on_the_parsed_document
    assert_empty check("#{XML_PROLOG}<?note <!DOCTYPE root> <![CDATA[ ?>\n<!-- <!DOCTYPE a> <![CDATA[ -->\n<a/>")
  end

  def test_extension_namespace_prefix_is_appropriate
    assert_empty check(%(#{XML_PROLOG}<root xmlns="urn:a"><b:child xmlns:b="urn:b"><b:leaf/></b:child></root>))
  end

  def test_byte_order_mark_must_agree_with_the_content
    assert_equal [:hint], check("\uFEFF#{XML_PROLOG}<a/>").map(&:first)
    swapped = "\xFE\xFF".b + encoded(UTF16, bom: false).b
    assert_finding :error, /Byte Order Mark is UTF-16BE but the content is UTF-16LE/, swapped, :cinecanvas
  end

  def test_cinecanvas_accepts_utf16_in_either_byte_order
    [Encoding::UTF_16LE, Encoding::UTF_16BE].each do |order|
      assert_empty check(encoded(UTF16, order), :cinecanvas)
      assert_equal [:error], check(encoded(UTF16, order, bom: false), :cinecanvas).map(&:first)
      assert_finding :error, /#{order.name} without Byte Order Mark/, encoded(UTF16, order, bom: false), :cinecanvas
    end
    assert_finding :hint, /not upper case/, encoded(UTF16.sub('UTF-16', 'utf-16')), :cinecanvas
  end

  def test_cinecanvas_encoding_name_is_utf8_or_utf16_exactly
    %w[UTF-16LE UTF-16BE UTF-8 ISO-8859-1].each do |name|
      assert_finding :error, /XML declaration encoding/, encoded(UTF16.sub('UTF-16', name)), :cinecanvas
    end
    assert_finding :error, /encoding is "UTF-16", the content is UTF-8/, UTF16, :cinecanvas
  end

  def test_cdata_is_only_a_hint_in_smpte_composition_playlists
    [V::Interop_cpl, V::Smpte_cpl].each do |namespace|
      with_inspection_fixture do
        write_cpl(namespace: namespace)
        path = File.join(@directory, 'CPL.xml')
        File.write(path, File.read(path).sub('Metadata test', '<![CDATA[Metadata test]]>'))
        write_package
        result = inspect_fixture
        prohibited = ->(message) { message.start_with?("CPL #{fixture_uuid(3)}: Prohibited CDATA present") }
        assert_equal namespace == V::Smpte_cpl, result[:hints].any?(&prohibited)
        refute result[:errors].any?(&prohibited), result[:errors].inspect
        composition = result[:inspection_run].compositions.values.first
        assert_equal namespace == V::Smpte_cpl, composition.checks.any? { |check| check.kind == :xml_constraints && check.status == :hint }
      end
    end
  end

  def test_prefixed_smpte_assetmap_uses_its_own_encoding_rules
    with_inspection_fixture do
      original = File.join(@directory, 'ASSETMAP')
      path = "#{original}.xml"
      xml = File.read(original).sub(V::Interop_am, V::Smpte_am).sub('xmlns=', 'xmlns:am=')
      xml = xml.gsub(%r{<(/?)([A-Za-z]+)}) { "<#{$1}am:#{$2}" }.sub('<am:PackingList/>', '<am:PackingList>true</am:PackingList>')
      File.rename(original, path)
      File.binwrite(path, xml)
      result = inspect_fixture
      map = result[:inspection_run].assetmaps.fetch(fixture_uuid(1))
      refute map.checks.any? { |check| check.kind == :xml_constraints }

      File.binwrite(path, encoded(xml.sub('UTF-8', 'UTF-16')))
      result = inspect_fixture
      assert result[:errors].any? { |line| line.include?("AM #{fixture_uuid(1)}: Encoded as UTF-16LE") }
    end
  end

  def test_missing_encoding_is_accepted_in_interop_infrastructure
    with_inspection_fixture do
      %w[ASSETMAP PKL.xml CPL.xml].each do |file|
        path = File.join(@directory, file)
        File.write(path, File.read(path).sub(' encoding="UTF-8"') { |attr| ' ' * attr.size })
      end
      result = inspect_fixture
      assert_empty result[:errors]
      refute result[:hints].any? { |message| message.include?('XML declaration') }
    end
  end
end

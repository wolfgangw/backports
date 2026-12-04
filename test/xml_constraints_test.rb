# frozen_string_literal: true
require 'minitest/autorun'
require_relative 'support/inspection_fixture'

class XmlConstraintsTest < Minitest::Test
  include InspectionFixture
  Constraints = DcpInspect::Inspection::XmlConstraints

  # [severity, ST 429-17 clause] per finding
  def clauses(data, normative = true)
    Constraints.findings(data.b, normative).map { |severity, message| [severity, message[/ (4\.\d)\)\z/, 1]] }
  end

  def test_compliant_documents_have_no_findings
    ['', ' standalone="no"'].product(["\n", "\r\n"]).each do |standalone, ending|
      assert_empty clauses(%(<?xml version="1.0" encoding="UTF-8"#{standalone}?>\n<a xmlns="urn:x">é</a>#{ending}))
    end
    assert_empty clauses("#{XML_PROLOG}<!-- <!DOCTYPE a> <![CDATA[ -->\n<a/>\n")
  end

  def test_shall_constraints_are_errors_only_where_normative
    {
      "<a/>\n" => '4.2',
      %(<?xml version="1.1" encoding="UTF-8"?>\n<a/>\n) => '4.2',
      %(<?xml version="1.0"?>\n<a/>\n) => '4.2',
      %(<?xml version="1.0" encoding="ISO-8859-1"?>\n<a/>\n) => '4.2',
      %(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n<a/>\n) => '4.2',
      "#{XML_PROLOG}<!DOCTYPE a>\n<a/>\n" => '4.4',
      "#{XML_PROLOG}<a><![CDATA[x]]></a>\n" => '4.4',
      "#{XML_PROLOG}<a>\xE9</a>\n" => '4.1'
    }.each do |data, clause|
      assert_equal [[:error, clause]], clauses(data), data.inspect
      assert_equal [[:hint, clause]], clauses(data, false), data.inspect
    end
  end

  def test_should_constraints_are_hints_even_where_normative
    {
      "\uFEFF#{XML_PROLOG}<a/>\n" => '4.3',
      "#{XML_PROLOG}<a/>" => '4.3',
      "#{XML_PROLOG}<a/>\n\n" => '4.3',
      %(#{XML_PROLOG}<p:a xmlns:p="urn:x"/>\n) => '4.5'
    }.each do |data, clause|
      assert_equal [[:hint, clause]], clauses(data), data.inspect
    end
  end

  def test_composition_playlist_severity_follows_its_namespace
    { V::Interop_cpl => :hints, V::Smpte_cpl => :errors }.each do |namespace, list|
      with_inspection_fixture do
        write_cpl(namespace: namespace)
        path = File.join(@directory, 'CPL.xml')
        File.write(path, File.read(path).sub(' encoding="UTF-8"', ''))
        write_package
        result = inspect_fixture
        assert result[list].any? { |message| message.start_with?("CPL #{fixture_uuid(3)}: XML prolog encoding is absent") }, result[list].inspect
        composition = result[:inspection_run].compositions.values.first
        assert composition.checks.any? { |check| check.kind == :xml_constraints }
      end
    end
  end
end

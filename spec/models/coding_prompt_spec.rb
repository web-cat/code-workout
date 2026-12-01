require 'spec_helper'

describe CodingPrompt do
  describe '#parse_JUnit_tests' do
    before do
      allow_any_instance_of(TestCase).to receive(:save).and_return(true)
    end

    def build_prompt(test_script)
      prompt = CodingPrompt.new(test_script: test_script)
      allow(prompt).to receive(:language).and_return('Java')
      allow(prompt).to receive(:test_file_name).and_return('/tmp/AnswerTest.java')
      allow(File).to receive(:write)
      prompt
    end

    it 'captures @Description strings containing escaped quotes and embedded parentheses' do
      prompt = build_prompt(<<~JAVA)
        import org.junit.Test;
        public class AnswerTest {
          @Test
          @Description("stringLengths(list(\\"hello\\", \\"world!\\")) -> {\\"hello\\"=5, \\"world!\\"=6}")
          public void test1() {
          }
        }
      JAVA

      prompt.send(:parse_JUnit_tests)

      expect(prompt.test_cases.size).to eq(1)
      expect(prompt.test_cases.first.description).to eq(
        'stringLengths(list("hello", "world!")) -> {"hello"=5, "world!"=6}'
      )
    end

    it 'captures @Hint and @NegativeFeedback strings containing escaped quotes and parentheses' do
      prompt = build_prompt(<<~JAVA)
        import org.junit.Test;
        public class AnswerTest {
          @Test
          @Hint("foo(\\"bar\\")")
          @NegativeFeedback("failed on foo(\\"bar\\")")
          public void test1() {
          }
        }
      JAVA

      prompt.send(:parse_JUnit_tests)

      expect(prompt.test_cases.size).to eq(1)
      expect(prompt.test_cases.first.description).to eq('foo("bar")')
      expect(prompt.test_cases.first.negative_feedback).to eq('failed on foo("bar")')
    end
  end
end

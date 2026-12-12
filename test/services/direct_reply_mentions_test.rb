require "test_helper"

class DirectReplyMentionsTest < ActiveSupport::TestCase

  Human = Struct.new(:id, :first_name, :full_name)
  Resident = Struct.new(:id, :name)
  Room = Struct.new(:agents)
  Post = Struct.new(:content, :user_id, :chat)
  AgentPost = Struct.new(:content, :user_id, :agent_id, :chat)

  setup do
    @daniel = Human.new(1, "Daniel", "Daniel Smith")
    @jane = Human.new(2, "Jane", "Jane Doe")
    @users = [ @daniel, @jane ]
    @residents = [ Resident.new(1, "Mira") ]
  end

  test "first and full names are case insensitive and return distinct IDs in mention order" do
    assert_equal [ 2, 1 ], match("@JANE DOE, @daniel! @Daniel Smith @Jane")
  end

  test "a direct tag needs no question or inference" do
    UtilityInference.stub :structured, ->(**) { flunk "No inference" } do
      UtilityInference.stub :decide, ->(**) { flunk "No inference" } do
        assert_equal [ 1 ], match("@Daniel, here is the file.")
        assert_empty match("Daniel, can you check this?")
      end
    end
  end

  test "only supplied eligible humans match and email is never an alias" do
    assert_empty match("@Jane @missing@example.com", users: [ @daniel ])
    nameless = Human.new(3, nil, nil)
    assert_empty match("@test @test@example.com", users: [ nameless ])
    assert_equal [ 1 ], match("@Daniel", users: [ @daniel, @daniel ])
    assert_empty match(nil)
    assert_empty match("@Daniel", users: [])
  end

  test "human and resident authors can tag humans but human authors cannot tag themselves" do
    assert_equal [ 1, 2 ], match("@Daniel @Jane")
    assert_equal [ 2 ], match("@Daniel @Jane", author: 1)
    assert_empty match("@Mira")
  end

  test "self exclusion happens after shared alias ambiguity" do
    other = Human.new(3, "Daniel", "Daniel Jones")
    assert_empty match("@Daniel", users: [ @daniel, other ], author: 1)
    assert_equal [ 3 ], match("@Daniel Jones", users: [ @daniel, other ], author: 1)
    assert_equal [ 1 ], match("@Daniel Smith", users: [ @daniel, other ])
  end

  test "identical full names are ambiguous even if one belongs to the author" do
    twin = Human.new(3, "Daniel", "Daniel Smith")
    assert_empty match("@Daniel Smith", users: [ @daniel, twin ], author: 1)
  end

  test "resident full and first names block human aliases" do
    @residents << Resident.new(2, "Daniel Jones")
    assert_empty match("@Daniel")
    assert_equal [ 1 ], match("@Daniel Smith")
    @residents << Resident.new(3, "Daniel Smith")
    assert_empty match("@Daniel Smith")
  end

  test "a resident's handoff tag picks the resident when a person shares the name" do
    lume = Human.new(3, "Lume", "Lume Tenner")
    @residents << Resident.new(2, "Lume")
    assert_empty match("@Lume", users: @users + [ lume ])
    tags = agent_match("@Lume over to you", users: @users + [ lume ])
    assert_equal [ 2 ], tags.ids
    assert_empty tags.ambiguous_ids
  end

  test "a handoff tag two residents share wakes neither and is reported" do
    @residents << Resident.new(2, "Mira Tenner") << Resident.new(3, "Mira")
    tags = agent_match("@Mira over to you, and @Mira Tenner too")
    assert_equal [ 2 ], tags.ids
    assert_equal [ [ 1, 2, 3 ] ], tags.ambiguous_ids
    assert_empty agent_match("`@Mira` in code").ambiguous_ids
  end

  test "longest full name wins over shorter full and first names" do
    shorter = Human.new(3, "Daniel", "Daniel Smith Jones")
    assert_equal [ 3 ], match("@Daniel Smith Jones", users: [ @daniel, shorter ])
    @residents << Resident.new(2, "Daniel Smith Jones")
    assert_empty match("@Daniel Smith Jones", users: [ @daniel, shorter ])
  end

  test "Unicode aliases use canonical normalization and case folding" do
    jose = Human.new(3, "José", "José Núñez")
    street = Human.new(4, "Straße", "Straße Müller")
    assert_equal [ 3, 4 ], match("@JOSE\u0301 NU\u0301ÑEZ @STRASSE", users: [ jose, street ])
    assert_empty match("@JoséOther @José\u0301x", users: [ jose ])
  end

  test "name boundaries reject longer handles and email substrings" do
    %w[@DanielOther @Daniel_foo @Daniel2 @Daniel-Smithson @Daniel.Smithson
       x@Daniel x.y@Daniel @@Daniel @Daniel@example.com].each do |content|
      assert_empty match(content), content
    end
    assert_equal [ 1 ], match("(@Daniel), @Daniel. @Daniel! @Daniel?")
    assert_empty match("@Daniel SmithOther", users: [ Human.new(3, nil, "Daniel Smith") ])
  end

  test "blockquotes nested quotes code fences and indented code are excluded" do
    [
      "> @Daniel\n>\n> @Jane",
      "> outer\n>> @Daniel",
      "```ruby\n@Daniel\n@Jane\n```",
      "~~~\n@Daniel\n~~~",
      "    @Daniel\n    @Jane",
      "`@Daniel` and ``@Jane``"
    ].each { |content| assert_empty match(content), content }
    assert_equal [ 2 ], match("> @Daniel\n\n@Jane")
    assert_equal [ 2 ], match("`@Daniel` @Jane")
  end

  test "links images autolinks and bare URLs are excluded including labels" do
    [
      "[@Daniel](https://example.com)",
      "[label](https://example.com/@Daniel)",
      "![alt @Daniel](https://example.com/image.png)",
      "<https://example.com/@Daniel>",
      "https://example.com/@Daniel",
      "www.example.com/@Daniel",
      "[@Daniel](javascript:alert)",
      "[@Daniel][ref]\n\n[ref]: https://example.com",
      "<person@Daniel>"
    ].each { |content| assert_empty match(content), content }
    assert_equal [ 2 ], match("[@Daniel](https://example.com) @Jane")
  end

  test "escaped tags do not match but escaped backslashes permit tags" do
    assert_empty match('\@Daniel \\@Jane')
    assert_empty match('\\\\\@Daniel')
    assert_equal [ 1 ], match('\\\\@Daniel')
    assert_equal [ 2 ], match('\@Daniel @Jane')
  end

  test "ordinary emphasis can contain tags without concatenating excluded code" do
    assert_equal [ 1 ], match("**@Daniel Smith**")
    assert_equal [ 1 ], match("@Daniel **Smith**")
    assert_empty match("@`ignored`Daniel")
  end

  test "plain prose quotation marks are not Markdown blockquotes" do
    assert_equal [ 1 ], match('He wrote "@Daniel" in the message.')
  end

  test "a resident addressed by name without an @ at the start of a line or sentence" do
    residents = [ Resident.new(1, "Mira"), Resident.new(2, "Reed"), Resident.new(3, "Lume Tenner") ]
    assert_equal [ 1 ], addressed("Mira, can you look?", residents: residents)
    assert_equal [ 2 ], addressed("Done. Reed: over to you.", residents: residents)
    assert_equal [ 1, 2 ], addressed("First pass.\n\nMira, the brief.\n\n- Reed: the tests", residents: residents)
    assert_equal [ 1 ], addressed("**Mira**, have a look", residents: residents)
    assert_equal [ 3 ], addressed("Lume, and Lume Tenner: both", residents: residents)
  end

  test "a passing or possessive mention, a lowercase word, or a tag is not an address" do
    residents = [ Resident.new(1, "Mira"), Resident.new(2, "Will") ]
    assert_empty addressed("Mira caught this.", residents: residents)
    assert_empty addressed("Mira's review caught it.", residents: residents)
    assert_empty addressed("From Mira, in the other thread.", residents: residents)
    assert_empty addressed("will, I think, ship today", residents: residents)
    assert_empty addressed("Mirabel, hello", residents: residents)
    assert_empty addressed("@Mira, can you look?", residents: residents)
  end

  test "an address in a quote, code or a link, by the author, or of a shared name names no one" do
    residents = [ Resident.new(1, "Mira"), Resident.new(2, "Reed"), Resident.new(3, "Reed") ]
    assert_empty addressed("> Mira, can you look?", residents: residents)
    assert_empty addressed("```\nMira, can you look?\n```", residents: residents)
    assert_empty addressed("[Mira, look](https://example.com)", residents: residents)
    assert_empty addressed("Mira, note to self.", residents: residents, author: 1)
    assert_empty addressed("Reed, can you look?", residents: residents)
  end

  test "removing inline code, a link or a URL makes no line start, and real breaks still do" do
    residents = [ Resident.new(1, "Mira") ]
    assert_empty addressed("I used `git show` Mira: that was the example.", residents: residents)
    assert_empty addressed("See [the PR](https://example.com) Mira, before lunch.", residents: residents)
    assert_empty addressed("See https://example.com/x Mira, before lunch.", residents: residents)
    assert_empty addressed("![x](https://example.com/x.png) Mira, look", residents: residents)
    assert_empty addressed("In [JWdyQY](/conversations/JWdyQY) Mira, Lume and I talked.", residents: residents)
    assert_equal [ 1 ], addressed("I used `git show`.\nMira: that was the example.", residents: residents)
    assert_equal [ 1 ], addressed("> quoted\n\nMira, see above.", residents: residents)
    assert_equal [ 1 ], addressed("Done. `x` is merged. Mira, look.", residents: residents)
  end

  test "a name the tag parser cannot pick between is not suggested, whatever the case" do
    residents = [ Resident.new(1, "Mira"), Resident.new(2, "MIRA") ]
    assert_empty addressed("Mira, can you look?", residents: residents)
    tags = DirectReplyMentions.agent_tags(message: AgentPost.new("@Mira, can you look?", nil, nil, Room.new(residents)), users: [])
    assert_empty tags.ids
    assert_equal [ [ 1, 2 ] ], tags.ambiguous_ids
  end

  private

  def addressed(content, residents:, author: nil)
    DirectReplyMentions.addressed_agent_ids(message: AgentPost.new(content, nil, author, Room.new(residents)))
  end

  def agent_match(content, users: @users, author: nil)
    message = AgentPost.new(content, nil, author, Room.new(@residents))
    DirectReplyMentions.agent_tags(message: message, users: users)
  end

  def match(content, users: @users, author: nil)
    message = Post.new(content, author, Room.new(@residents))
    DirectReplyMentions.call(message: message, users: users)
  end

end

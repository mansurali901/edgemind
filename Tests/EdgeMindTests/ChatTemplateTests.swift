import XCTest
@testable import EdgeMind

final class ChatTemplateTests: XCTestCase {

    func testRendersChatMLWithOpenAssistantTurn() {
        let messages = [
            ChatMessage(role: .system, text: "You are helpful."),
            ChatMessage(role: .user, text: "Hi")
        ]
        let expected =
            "<|im_start|>system\nYou are helpful.<|im_end|>\n" +
            "<|im_start|>user\nHi<|im_end|>\n" +
            "<|im_start|>assistant\n"
        XCTAssertEqual(ChatTemplate.render(messages), expected)
    }

    func testEachMessageWrappedInImStartImEnd() {
        let rendered = ChatTemplate.render([ChatMessage(role: .user, text: "ping")])
        XCTAssertEqual(rendered, "<|im_start|>user\nping<|im_end|>\n<|im_start|>assistant\n")
    }

    func testDoesNotEmitLegacyRoleTags() {
        // Regression guard: the old `<|user|>` / `<|assistant|>` format produced
        // garbage from ChatML-trained models like SmolLM2.
        let rendered = ChatTemplate.render([ChatMessage(role: .user, text: "x")])
        XCTAssertFalse(rendered.contains("<|user|>"))
        XCTAssertFalse(rendered.contains("<|assistant|>"))
    }

    func testMultiTurnPreservesOrderAndDelimiters() {
        let messages = [
            ChatMessage(role: .user, text: "a"),
            ChatMessage(role: .assistant, text: "b"),
            ChatMessage(role: .user, text: "c")
        ]
        let expected =
            "<|im_start|>user\na<|im_end|>\n" +
            "<|im_start|>assistant\nb<|im_end|>\n" +
            "<|im_start|>user\nc<|im_end|>\n" +
            "<|im_start|>assistant\n"
        XCTAssertEqual(ChatTemplate.render(messages), expected)
    }
}

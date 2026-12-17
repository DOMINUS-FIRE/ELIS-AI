import Foundation
import llama

struct DialogueTurn: Codable {
    let user: String
    let assistant: String
    var privateResult: Bool? = nil
}

actor LocalBrain {
    private var model: OpaquePointer?
    private var context: OpaquePointer?
    private let contextLength = ProcessInfo.processInfo.physicalMemory >= 10_000_000_000 ? 4096 : 3072
    private var loadedPath: String?

    private var backendReady = false
    init() {}

    deinit {
        if let context { llama_free(context) }
        if let model { llama_model_free(model) }
    }

    func load(_ file: URL) throws {
        if context != nil && loadedPath == file.path { return }
        if let context { llama_free(context); self.context = nil }
        if let model { llama_model_free(model); self.model = nil }
        loadedPath = nil
        if !backendReady { llama_backend_init(); backendReady = true }
        var modelOptions = llama_model_default_params()
        #if targetEnvironment(simulator)
        modelOptions.n_gpu_layers = 0
        #else
        modelOptions.n_gpu_layers = 99
        #endif
        guard let loaded = file.path.withCString({ llama_model_load_from_file($0, modelOptions) }) else {
            throw ELISFailure.message("Не удалось открыть Qwen. Нужен совместимый GGUF.")
        }
        var options = llama_context_default_params()
        options.n_ctx = UInt32(contextLength)
        options.n_batch = 256
        options.n_ubatch = 128
        options.n_threads = Int32(min(4, max(1, ProcessInfo.processInfo.activeProcessorCount - 2)))
        options.n_threads_batch = options.n_threads
        guard let ctx = llama_init_from_model(loaded, options) else {
            llama_model_free(loaded)
            throw ELISFailure.message("iPhone не смог выделить память для модели.")
        }
        model = loaded
        context = ctx
        loadedPath = file.path
    }

    private func clean(_ string: String) -> String {
        string.replacingOccurrences(of: "<|", with: "‹|")
            .replacingOccurrences(of: "|>", with: "|›")
    }

    private func prompt(turns: [DialogueTurn], input: String, personal: String, results: [ToolResult], final: Bool) -> String {
        var system = "Ты Элис, личная голосовая помощница DOMINUS. Говори на языке пользователя кратко и естественно, от женского лица. Учитывай диалог, память и смысл уточнений. Не выдумывай факты. Правильно склоняй числительные. Соблюдай указания пользователя по обращению и стилю.\n" + ToolProtocol.instructions
        if final { system += "\nЛимит вызовов исчерпан. Сейчас только JSON с answer, используй уже полученные данные." }
        if !personal.isEmpty { system += "\nСведения, добровольно сообщённые пользователем в прошлых разговорах. Не выдумывай дополнительных фактов.\n" + clean(personal) }
        var result = "<|im_start|>system\n\(system)<|im_end|>\n"
        for turn in turns {
            result += "<|im_start|>user\n\(clean(turn.user))<|im_end|>\n"
            let previous = (try? JSONEncoder().encode(["answer": turn.assistant])).flatMap { String(data: $0, encoding: .utf8) } ?? turn.assistant
            result += "<|im_start|>assistant\n\(clean(previous))<|im_end|>\n"
        }
        result += "<|im_start|>user\n\(clean(input))<|im_end|>\n"
        for item in results {
            let callJSON = (try? JSONEncoder().encode(item.call)).flatMap { String(data: $0, encoding: .utf8) } ?? item.call.tool.rawValue
            result += "<|im_start|>assistant\n" + clean(callJSON) + "<|im_end|>\n"
            result += "<|im_start|>user\n<tool_response>\n" + clean(String(item.content.prefix(1800))) + "\n</tool_response><|im_end|>\n"
        }
        return result + "<|im_start|>assistant\n<think>\n\n</think>\n\n"
    }

    private func tokenize(_ text: String, _ vocab: OpaquePointer) throws -> [llama_token] {
        let bytes = Array(text.utf8CString)
        var tokens = [llama_token](repeating: 0, count: bytes.count + 8)
        let count = bytes.withUnsafeBufferPointer { source in
            tokens.withUnsafeMutableBufferPointer { destination in
                llama_tokenize(vocab, source.baseAddress, Int32(bytes.count - 1),
                               destination.baseAddress, Int32(destination.count), false, true)
            }
        }
        guard count > 0 else { throw ELISFailure.message("Не удалось подготовить запрос.") }
        return Array(tokens.prefix(Int(count)))
    }

    func decide(_ input: String, history: [DialogueTurn], personal: String = "", results: [ToolResult] = [], final: Bool = false) throws -> ModelDecision? {
        try Task.checkCancellation()
        guard let context, let model, let vocab = llama_model_get_vocab(model) else {
            throw ELISFailure.message("Нейросеть ещё не готова.")
        }
        let generationLimit = 384
        var turns = Array(history.suffix(6))
        let input = String(input.prefix(1800))
        var tokens = try tokenize(prompt(turns: turns, input: input, personal: String(personal.prefix(1200)), results: results, final: final), vocab)
        while tokens.count > contextLength - generationLimit && !turns.isEmpty {
            turns.removeFirst()
            tokens = try tokenize(prompt(turns: turns, input: input, personal: String(personal.prefix(1200)), results: results, final: final), vocab)
        }
        guard tokens.count <= contextLength - generationLimit else {
            throw ELISFailure.message("Слишком длинная фраза. Попробуй сказать короче.")
        }
        llama_memory_clear(llama_get_memory(context), false)
        for start in stride(from: 0, to: tokens.count, by: 256) {
            try Task.checkCancellation()
            var chunk = Array(tokens[start..<min(start + 256, tokens.count)])
            let decode = chunk.withUnsafeMutableBufferPointer { buffer in
                llama_decode(context, llama_batch_get_one(buffer.baseAddress, Int32(buffer.count)))
            }
            guard decode == 0 else { throw ELISFailure.message("Ошибка обработки запроса Qwen.") }
        }
        guard let sampler = llama_sampler_chain_init(llama_sampler_chain_default_params()) else {
            throw ELISFailure.message("Не удалось запустить генерацию.")
        }
        defer { llama_sampler_free(sampler) }
        let grammar = final ? ToolProtocol.grammar.replacingOccurrences(of: "(answer | weather | simple | named | offset | relative | alarm | cancel | numeric | compose | event)", with: "answer") : ToolProtocol.grammar
        guard let constrained = grammar.withCString({ g in "root".withCString { root in llama_sampler_init_grammar(vocab, g, root) } }) else {
            throw ELISFailure.message("Не удалось подготовить протокол инструментов.")
        }
        llama_sampler_chain_add(sampler, constrained)
        llama_sampler_chain_add(sampler, llama_sampler_init_top_k(32))
        llama_sampler_chain_add(sampler, llama_sampler_init_top_p(0.90, 1))
        llama_sampler_chain_add(sampler, llama_sampler_init_temp(0.2))
        llama_sampler_chain_add(sampler, llama_sampler_init_dist(0xFFFFFFFF))
        var output = [UInt8]()
        for _ in 0..<generationLimit {
            try Task.checkCancellation()
            var next = llama_sampler_sample(sampler, context, -1)
            if llama_vocab_is_eog(vocab, next) { break }
            var piece = [CChar](repeating: 0, count: 512)
            let n = piece.withUnsafeMutableBufferPointer { buffer in
                llama_token_to_piece(vocab, next, buffer.baseAddress, Int32(buffer.count), 0, false)
            }
            if n > 0 && n <= piece.count { output += piece.prefix(Int(n)).map { UInt8(bitPattern: $0) } }
            if output.last == 125, let decision = ModelDecision.parse(String(decoding: output, as: UTF8.self)) { return decision }
            let decode = withUnsafeMutablePointer(to: &next) { pointer in
                llama_decode(context, llama_batch_get_one(pointer, 1))
            }
            guard decode == 0 else { break }
        }
        return ModelDecision.parse(String(decoding: output, as: UTF8.self))
    }
}

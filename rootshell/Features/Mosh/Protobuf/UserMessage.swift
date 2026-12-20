//
//  UserMessage.swift
//  rootshell
//
//  Mosh UserMessage protobuf (client → server messages)
//
//  Clean-room implementation based on mosh protocol documentation.
//

import Foundation

/// Client → Server message containing user input
///
/// Protobuf wire format:
/// - Field 1 (repeated): Instruction submessage
///
/// Instruction submessage (extensions):
/// - Field 2 (optional): keystroke (Keystroke message)
/// - Field 3 (optional): resize (ResizeMessage)
///
/// Keystroke message:
/// - Field 4: keys (bytes)
///
/// ResizeMessage:
/// - Field 5: width (int32)
/// - Field 6: height (int32)
struct UserMessage: Sendable {

    /// Instructions in this message
    var instructions: [Instruction] = []

    // MARK: - Instruction Types

    /// A single user instruction (keystroke or resize)
    enum Instruction: Sendable {
        /// Keystroke with raw key bytes
        case keystroke(Data)

        /// Terminal resize
        case resize(width: UInt32, height: UInt32)
    }

    // MARK: - Initialization

    nonisolated init() {}

    /// Creates a message with a single keystroke
    nonisolated init(keystroke: Data) {
        self.instructions = [.keystroke(keystroke)]
    }

    /// Creates a message with a resize instruction
    nonisolated init(width: UInt32, height: UInt32) {
        self.instructions = [.resize(width: width, height: height)]
    }

    /// Appends a keystroke
    nonisolated mutating func addKeystroke(_ data: Data) {
        instructions.append(.keystroke(data))
    }

    /// Appends a resize
    nonisolated mutating func addResize(width: UInt32, height: UInt32) {
        instructions.append(.resize(width: width, height: height))
    }

    // MARK: - Serialization

    /// Serializes to protobuf wire format
    nonisolated func serialize() throws -> Data {
        var data = Data()

        for instruction in instructions {
            // Each instruction is a nested message in field 1
            let instructionData = try serializeInstruction(instruction)
            appendTag(fieldNumber: 1, wireType: .lengthDelimited, to: &data)
            appendVarint(Int64(instructionData.count), to: &data)
            data.append(instructionData)
        }

        return data
    }

    nonisolated private func serializeInstruction(_ instruction: Instruction) throws -> Data {
        var data = Data()

        switch instruction {
        case .keystroke(let keyData):
            // Field 2: keystroke (Keystroke message)
            var keystrokeData = Data()
            // Keystroke field 4: keys (bytes)
            appendTag(fieldNumber: 4, wireType: .lengthDelimited, to: &keystrokeData)
            appendVarint(Int64(keyData.count), to: &keystrokeData)
            keystrokeData.append(keyData)

            appendTag(fieldNumber: 2, wireType: .lengthDelimited, to: &data)
            appendVarint(Int64(keystrokeData.count), to: &data)
            data.append(keystrokeData)

        case .resize(let width, let height):
            // Field 3: resize (ResizeMessage)
            var resizeData = Data()
            // ResizeMessage field 5: width
            appendTag(fieldNumber: 5, wireType: .varint, to: &resizeData)
            appendVarint(Int64(width), to: &resizeData)
            // ResizeMessage field 6: height
            appendTag(fieldNumber: 6, wireType: .varint, to: &resizeData)
            appendVarint(Int64(height), to: &resizeData)

            appendTag(fieldNumber: 3, wireType: .lengthDelimited, to: &data)
            appendVarint(Int64(resizeData.count), to: &data)
            data.append(resizeData)
        }

        return data
    }

    /// Deserializes from protobuf wire format
    nonisolated static func deserialize(_ data: Data) throws -> UserMessage {
        var message = UserMessage()
        message.instructions = try parseRepeatedSubmessages(
            data: data,
            messageType: "UserMessage",
            parse: parseInstruction
        )
        return message
    }

    nonisolated private static func parseInstruction(_ data: Data) throws -> Instruction {
        var offset = 0
        var keystroke: Data?
        var resizeWidth: UInt32?
        var resizeHeight: UInt32?

        while offset < data.count {
            let (tag, newOffset) = try decodeVarint(data, from: offset)
            offset = newOffset

            let fieldNumber = Int(tag >> 3)
            let wireType = WireType(rawValue: Int(tag & 0x7))

            switch fieldNumber {
            case 2:  // keystroke (Keystroke message)
                guard wireType == .lengthDelimited else {
                    throw MoshError.protobufDeserializationFailed(
                        messageType: "Instruction",
                        reason: "Expected message for keystroke"
                    )
                }
                let (keystrokeData, endOffset) = try decodeLengthDelimited(data, from: offset, messageType: "Instruction")

                // Parse Keystroke submessage to get field 4 (keys)
                var keystrokeOffset = 0
                while keystrokeOffset < keystrokeData.count {
                    let (keystrokeTag, keystrokeNewOffset) = try decodeVarint(keystrokeData, from: keystrokeOffset)
                    keystrokeOffset = keystrokeNewOffset
                    let keystrokeField = Int(keystrokeTag >> 3)
                    let keystrokeWireType = WireType(rawValue: Int(keystrokeTag & 0x7))

                    if keystrokeField == 4, keystrokeWireType == .lengthDelimited {  // keys field
                        let (keys, keysEndOffset) = try decodeLengthDelimited(keystrokeData, from: keystrokeOffset, messageType: "Keystroke")
                        keystroke = keys
                        keystrokeOffset = keysEndOffset
                    } else {
                        keystrokeOffset = try skipField(keystrokeData, from: keystrokeOffset, wireType: keystrokeWireType ?? .varint)
                    }
                }
                offset = endOffset

            case 3:  // resize (ResizeMessage)
                guard wireType == .lengthDelimited else {
                    throw MoshError.protobufDeserializationFailed(
                        messageType: "Instruction",
                        reason: "Expected message for resize"
                    )
                }
                let (resizeData, endOffset) = try decodeLengthDelimited(data, from: offset, messageType: "Instruction")

                // Parse ResizeMessage submessage
                var resizeOffset = 0
                while resizeOffset < resizeData.count {
                    let (resizeTag, resizeNewOffset) = try decodeVarint(resizeData, from: resizeOffset)
                    resizeOffset = resizeNewOffset
                    let resizeField = Int(resizeTag >> 3)
                    let resizeWireType = WireType(rawValue: Int(resizeTag & 0x7))

                    if resizeField == 5, resizeWireType == .varint {  // width
                        let (w, wOffset) = try decodeUInt32(resizeData, from: resizeOffset, messageType: "ResizeMessage")
                        resizeWidth = w
                        resizeOffset = wOffset
                    } else if resizeField == 6, resizeWireType == .varint {  // height
                        let (h, hOffset) = try decodeUInt32(resizeData, from: resizeOffset, messageType: "ResizeMessage")
                        resizeHeight = h
                        resizeOffset = hOffset
                    } else {
                        resizeOffset = try skipField(resizeData, from: resizeOffset, wireType: resizeWireType ?? .varint)
                    }
                }
                offset = endOffset

            default:
                offset = try skipField(data, from: offset, wireType: wireType ?? .varint)
            }
        }

        // Return appropriate instruction type
        if let key = keystroke {
            return .keystroke(key)
        } else if let w = resizeWidth, let h = resizeHeight {
            return .resize(width: w, height: h)
        }

        throw MoshError.protobufDeserializationFailed(
            messageType: "Instruction",
            reason: "No valid instruction found"
        )
    }
}

/// A value that a test changes after a closure has captured it.
@MainActor final class Changing<Value> {
  var value: Value
  init(_ value: Value) { self.value = value }
}

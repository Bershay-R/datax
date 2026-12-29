import 'dart:io';

/// Classifies native TLS errors without inspecting exception strings.
bool isTlsError(Object? error) => error is TlsException;

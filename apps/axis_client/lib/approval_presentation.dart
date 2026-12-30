// Exact, fixed host record copy only. Never modifies authorization payload,
// action identity, digest input, or an unrecognized title/description.
String approvalTitleForDisplay(Map? record, bool english) {
  final title = record?['title']?.toString() ?? '';
  return switch (title) {
    '保存演练标记' => english ? 'Save local marker' : '保存本地标记',
    'Demo marker A' => english ? 'Local marker A' : '本地标记 A',
    'Demo marker B' => english ? 'Local marker B' : '本地标记 B',
    _ => title,
  };
}

String approvalDescriptionForDisplay(Map? record, bool english) {
  final description = record?['description']?.toString() ?? '';
  return switch (description) {
    'Record exactly one harmless SQLite marker. No files, shell commands, external action or AI call.' ||
    'Record one harmless SQLite marker; no shell command, no AI call, no external action.' =>
      english ? description : '仅保存一个无害 SQLite 标记；不运行命令、不调用 AI、不操作文件或外部服务。',
    _ => description,
  };
}

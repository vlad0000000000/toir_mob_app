/// Статус поддержки сервером единого создания задач по проблеме и выбора
/// направления (`GET /v1/custom_role/problem-options`, бэкенд `04a8858`).
///
/// Новая единая отправка (`create_problem_task=true`) включается **только**
/// при [supported]: старый сервер незнакомые поля формы молча проигнорирует и
/// вернёт `201` без создания задачи «Проблема».
enum ProblemDirectionsSupport {
  /// Сервер ещё не опрашивался (холодный старт / офлайн до первого ответа).
  unknown,

  /// Сервер подтвердил поддержку (`200` или `304` на `/problem-options`).
  supported,

  /// Старый сервер (`404` или `405` на `/problem-options`) — используем
  /// прежний 2-шаговый поток с `PeriodicTaskRequest`.
  unsupported;

  static ProblemDirectionsSupport fromStored(String? raw) => switch (raw) {
        'supported' => ProblemDirectionsSupport.supported,
        'unsupported' => ProblemDirectionsSupport.unsupported,
        _ => ProblemDirectionsSupport.unknown,
      };

  String? get storageValue => switch (this) {
        ProblemDirectionsSupport.supported => 'supported',
        ProblemDirectionsSupport.unsupported => 'unsupported',
        ProblemDirectionsSupport.unknown => null,
      };
}

/// Активное направление компании для выбора при создании задачи по проблеме
/// (`GET /v1/custom_role/problem-options`).
class ProblemDirectionOption {
  final int id;
  final String uuid;
  final String name;
  final String? description;

  const ProblemDirectionOption({
    required this.id,
    required this.uuid,
    required this.name,
    this.description,
  });

  static ProblemDirectionOption? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final uuid = (raw['uuid'] as String? ?? '').trim();
    final name = (raw['name'] as String? ?? '').trim();
    if (uuid.isEmpty || name.isEmpty) return null;
    final idRaw = raw['id'];
    final id = idRaw is num ? idRaw.toInt() : 0;
    final descRaw = raw['description'];
    final desc = descRaw is String ? descRaw.trim() : null;
    return ProblemDirectionOption(
      id: id,
      uuid: uuid,
      name: name,
      description: desc != null && desc.isNotEmpty ? desc : null,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'uuid': uuid,
        'name': name,
        if (description != null && description!.isNotEmpty)
          'description': description,
      };

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ProblemDirectionOption &&
          runtimeType == other.runtimeType &&
          uuid == other.uuid;

  @override
  int get hashCode => uuid.hashCode;
}

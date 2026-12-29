import 'dart:async';

import 'package:datax/datax.dart';
import 'package:material_ui/material_ui.dart';

import 'projects.dart';

void main() => runApp(const ProjectsApp());

class ProjectsApp extends StatelessWidget {
  const ProjectsApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'DataX Projects',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xff126458)),
      scaffoldBackgroundColor: const Color(0xfff5f7f6),
      inputDecorationTheme: const InputDecorationThemeData(
        filled: true,
        fillColor: Colors.white,
        border: OutlineInputBorder(),
      ),
    ),
    home: const Projects(),
  );
}

class Projects extends StatefulWidget {
  const Projects({super.key, this.server});
  final DemoServer? server;
  @override
  State<Projects> createState() => _ProjectsState();
}

class _ProjectsState extends State<Projects> {
  static const origin = String.fromEnvironment('API_ORIGIN');
  static const demo = origin == '';
  late final server = widget.server ?? DemoServer();
  late final api = DataX(
    demo ? 'https://demo.invalid' : origin,
    transport: demo ? server.send : null,
    // Expose the demo's single simulated timeout. Live GETs use normal recovery.
    policy: const RequestPolicy(retry: !demo),
    validation: projectErrors,
  );
  late final projects = api.query('/projects', decode: listOf(Project.decode));
  final name = TextEditingController();
  late final count = projects.select((state) => state.data?.length);
  late final save = Command(
    () => api.post(
      '/projects',
      body: {'name': name.text.trim()},
      decode: Project.decode,
      invalidates: [projects],
    ),
  );

  @override
  void dispose() {
    save.dispose();
    projects.dispose();
    name.dispose();
    unawaited(api.close());
    super.dispose();
  }

  Future<void> _submit() async {
    if (save.value.busy) return;
    final result = await save.run();
    if (!mounted) return;
    if (result case Ok<Project>()) name.clear();
    final message = switch (result) {
      Ok<Project>() => 'Saved. Updating the list…',
      Pending<Project>() =>
        'Accepted. Check the project status before submitting again.',
      Err<Project>(:final failure)
          when failure.kind == FailureKind.unknownOutcome =>
        'We couldn’t confirm the save. Check your projects before trying again.',
      Err<Project>(:final failure) when failure.fields.containsKey('name') =>
        null,
      Err<Project>() => 'Could not save. Review the project and try again.',
    };
    if (message != null) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 680),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Icon(
                      Icons.layers_rounded,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                    const SizedBox(width: 8),
                    Text(
                      demo ? 'DataX   /   Local demo' : 'DataX   /   Live API',
                      style: Theme.of(context).textTheme.labelLarge,
                    ),
                    const Spacer(),
                    if (demo)
                      PopupMenuButton<String>(
                        tooltip: 'Demo options',
                        onSelected: (_) {
                          server.loseNextSave = true;
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(
                              content: Text(
                                'The next valid save will lose its response.',
                              ),
                            ),
                          );
                        },
                        itemBuilder: (_) => const [
                          PopupMenuItem(
                            value: 'timeout',
                            child: Text('Lose next save response'),
                          ),
                        ],
                      ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: ValueListenableBuilder(
                        valueListenable: count,
                        builder: (context, length, _) => Text(
                          length == null ? 'Projects' : 'Projects ($length)',
                          style: Theme.of(context).textTheme.headlineSmall
                              ?.copyWith(fontWeight: FontWeight.w700),
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: projects.refresh,
                      icon: const Icon(Icons.refresh),
                      label: const Text('Refresh'),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Expanded(
                  child: DataView(
                    query: projects,
                    warning: (context, failure, age) => Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: const Color(0xffffedca),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Semantics(
                        liveRegion: true,
                        child: Text(
                          '${save.value.result is Ok ? "Saved. The list could not refresh" : "Refresh failed"} '
                          '(${failure.kind.name}). Showing projects from ${age?.inSeconds ?? 0}s ago.',
                          style: const TextStyle(color: Color(0xff684000)),
                        ),
                      ),
                    ),
                    empty: (_) => const Center(child: Text('No projects yet')),
                    builder: (_, items) => RefreshIndicator(
                      onRefresh: projects.refresh,
                      child: ListView.separated(
                        physics: const AlwaysScrollableScrollPhysics(),
                        itemCount: items.length,
                        separatorBuilder: (_, _) => const SizedBox(height: 8),
                        itemBuilder: (_, i) => ListTile(
                          tileColor: Colors.white,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                          leading: CircleAvatar(
                            child: Icon(
                              i == 0
                                  ? Icons.inbox_outlined
                                  : Icons.folder_outlined,
                            ),
                          ),
                          title: Text(items[i].name),
                        ),
                      ),
                    ),
                  ),
                ),
                if (demo)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      'The second read times out. Refresh again to recover.',
                    ),
                  ),
                ValueListenableBuilder(
                  valueListenable: save,
                  builder: (_, state, _) => Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: TextField(
                          controller: name,
                          enabled: !state.busy,
                          onSubmitted: (_) => _submit(),
                          decoration: InputDecoration(
                            labelText: 'Project name',
                            errorText:
                                state.result?.error?.fields['name'] ==
                                    'tooShort'
                                ? 'Enter at least 3 characters.'
                                : null,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      SizedBox(
                        height: 56,
                        child: FilledButton(
                          onPressed: state.busy ? null : _submit,
                          child: Text(state.busy ? 'Saving…' : 'Create'),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

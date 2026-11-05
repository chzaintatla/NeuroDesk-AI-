import 'package:flutter/material.dart';
import 'package:neurodesk_desktop/core/permissions/pending_approvals.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:neurodesk_desktop/features/browser/form_screen.dart';

/// The Fill a Form screen against a pretend server: the review lists every field and file, edits go to the server,
/// and Approve and submit asks first and approves the exact draft shown.
/// The screen shows approval questions for tasks started from it, so it needs the app's providers. Here the
/// approvals list is empty and does no network, so these tests stay about the form.
class _NoApprovals extends PendingApprovals {
  @override
  PendingState build() => const PendingState();
  @override
  Future<void> refresh() async {}
}

Widget _host(Widget screen) => ProviderScope(overrides: [pendingApprovalsProvider.overrideWith(_NoApprovals.new)], child: MaterialApp(home: screen));

void main() {
  late List<String> calls;
  late List<Map<String, dynamic>?> bodies;
  var canApprove = true;
  var needsFinal = false;

  Map<String, dynamic> review() => {
        'session_id': 1, 'status': 'READY_FOR_REVIEW', 'title': 'Job Application', 'domain': 'forms.example.com', 'draft_version': 4, 'can_approve': canApprove,
        'needs_final_confirmation': needsFinal, 'risk': <String>[], 'blocking': <String>[],
        'fields': [
          {'key': 'full_name', 'label': 'Full name', 'type': 'text', 'required': true, 'display': 'Zain Ul Abidin', 'validation': 'valid', 'options': null, 'value': 'Zain Ul Abidin'},
          {'key': 'position', 'label': 'Position', 'type': 'select', 'required': true, 'display': 'QA Engineer', 'validation': 'valid', 'options': ['Flutter Developer', 'QA Engineer'], 'value': 'QA Engineer'},
          {'key': 'password', 'label': 'Account password', 'type': 'password', 'required': false, 'display': '(not filled by NeuroDesk)', 'validation': 'manual', 'sensitive': true},
          {'key': 'cv', 'label': 'CV', 'type': 'file', 'required': true, 'display': '—', 'validation': 'valid'},
        ],
        'attachments': [{'id': 1, 'field': 'cv', 'name': 'CV.pdf', 'size': 20480, 'source': 'pc', 'status': 'attached'}],
      };

  Future<Map<String, dynamic>> fake(String method, String path, [Map<String, dynamic>? body]) async {
    calls.add('$method $path');
    bodies.add(body);
    if (path == '/form-automation/sessions' && method == 'GET') {
      return {'_list': [{'id': 1, 'form_title': 'Job Application', 'domain': 'forms.example.com', 'workflow_status': 'READY_FOR_REVIEW', 'draft_version': 4}]};
    }
    if (path.endsWith('/review')) return review();
    if (path.endsWith('/approve')) return {'approval_id': 9};
    if (path.endsWith('/submit')) return {'id': 1, 'workflow_status': 'SUBMITTING'};
    if (path.contains('/fields/')) return {'id': 1};
    if (path.endsWith('/attachments')) return {'id': 2};
    return {'id': 1, 'workflow_status': 'READY_FOR_REVIEW', 'draft_version': 4};
  }

  Future<void> pump(WidgetTester t) async {
    calls = [];
    bodies = [];
    canApprove = true;
    needsFinal = false;
    await t.binding.setSurfaceSize(const Size(1300, 900));
    await t.pumpWidget(_host(FormScreen(api: FormApi(call: fake))));
    await t.pumpAndSettle();
  }

  testWidgets('the review lists every field, the file, and marks what the user must do', (t) async {
    await pump(t);
    expect(find.text('Job Application — forms.example.com'), findsOneWidget);
    expect(find.text('Full name *'), findsOneWidget);
    expect(find.textContaining('Zain Ul Abidin'), findsOneWidget);
    expect(find.textContaining('CV.pdf (20 KB, attached)'), findsOneWidget);
    expect(find.byTooltip('Enter this yourself in the browser'), findsOneWidget); // the password: never filled by NeuroDesk
    expect(find.byKey(const Key('edit_password')), findsNothing);
  });

  testWidgets('editing a field and attaching a file go to the server', (t) async {
    await pump(t);
    await t.tap(find.byKey(const Key('edit_full_name')));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).last, 'Zain U. Abidin');
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(calls, contains('PATCH /form-automation/sessions/1/fields/full_name'));
    expect(bodies[calls.indexOf('PATCH /form-automation/sessions/1/fields/full_name')], {'value': 'Zain U. Abidin'});
    await t.tap(find.byKey(const Key('edit_cv')));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField).last, r'C:\Users\me\Documents\CV2.pdf');
    await t.tap(find.text('Check and attach'));
    await t.pumpAndSettle();
    expect(bodies[calls.indexOf('POST /form-automation/sessions/1/attachments')], {'field_key': 'cv', 'source': 'pc', 'path': r'C:\Users\me\Documents\CV2.pdf'});
  });

  testWidgets('approve and submit asks first, then approves the exact draft shown', (t) async {
    await pump(t);
    await t.tap(find.byKey(const Key('approve_submit')));
    await t.pumpAndSettle();
    expect(find.textContaining('will SUBMIT the form'), findsOneWidget);
    expect(calls.where((c) => c.endsWith('/approve') || c.endsWith('/submit')), isEmpty);
    await t.tap(find.text('Cancel').last);
    await t.pumpAndSettle();
    expect(calls.where((c) => c.endsWith('/approve') || c.endsWith('/submit')), isEmpty); // cancelling the dialog sends nothing
    await t.tap(find.byKey(const Key('approve_submit')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('confirm_submit')));
    await t.pumpAndSettle();
    final i = calls.indexOf('POST /form-automation/sessions/1/approve');
    expect(bodies[i], {'draft_version': 4, 'final_confirm': false});
    expect(calls.indexOf('POST /form-automation/sessions/1/submit'), greaterThan(i));
  });

  testWidgets('the button is disabled when the draft cannot be approved', (t) async {
    await pump(t);
    canApprove = false;
    await t.tap(find.byKey(const Key('revalidate')));
    await t.pumpAndSettle();
    final b = t.widget<FilledButton>(find.byKey(const Key('approve_submit')));
    expect(b.onPressed, isNull);
  });

  testWidgets('a declaration form sends the final confirmation with the approval', (t) async {
    await pump(t);
    needsFinal = true;
    await t.tap(find.byKey(const Key('revalidate')));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('approve_submit')));
    await t.pumpAndSettle();
    expect(find.textContaining('declaration or agreement'), findsOneWidget);
    await t.tap(find.byKey(const Key('confirm_submit')));
    await t.pumpAndSettle();
    expect(bodies[calls.lastIndexOf('POST /form-automation/sessions/1/approve')]!['final_confirm'], true);
  });

  testWidgets('starting a form with no chat explains what to do', (t) async {
    calls = [];
    bodies = [];
    await t.binding.setSurfaceSize(const Size(1300, 900));
    await t.pumpWidget(_host(FormScreen(api: FormApi(call: (m, p, [b]) async {
      calls.add('$m $p');
      if (p == '/form-automation/sessions') return {'_list': []};
      if (p == '/conversations') return {'_list': []};
      return {};
    }))));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('form_url')), 'https://forms.example.com/apply');
    await t.tap(find.byKey(const Key('start_form')));
    await t.pumpAndSettle();
    expect(find.byKey(const Key('form_error')), findsOneWidget);
    expect(calls.where((c) => c.startsWith('POST')), isEmpty);
  });

  testWidgets('saved details are listed with their source, can be added and deleted', (t) async {
    var items = [
      {'id': 1, 'label': 'Phone number', 'value': '+92 300 1234567', 'source': 'user', 'sensitive': false},
      {'id': 2, 'label': 'Passport number', 'value': '(sensitive, hidden)', 'source': 'user', 'sensitive': true},
    ];
    final log = <String>[];
    await t.binding.setSurfaceSize(const Size(1300, 900));
    await t.pumpWidget(_host(FormScreen(api: FormApi(call: (m, p, [b]) async {
      log.add('$m $p');
      if (p == '/form-automation/sessions') return {'_list': []};
      if (p == '/form-automation/profile' && m == 'GET') return {'_list': items};
      if (p == '/form-automation/profile' && m == 'PUT') {
        items = [...items, {'id': 3, 'label': b!['label'], 'value': b['value'], 'source': 'user', 'sensitive': false}];
        return items.last;
      }
      if (m == 'DELETE') {
        items = items.where((e) => '/form-automation/profile/${e['id']}' != p).toList();
        return {'ok': true};
      }
      return {};
    }))));
    await t.pumpAndSettle();
    await t.tap(find.byKey(const Key('open_saved')));
    await t.pumpAndSettle();
    expect(find.text('Phone number'), findsOneWidget);
    expect(find.textContaining('+92 300 1234567'), findsOneWidget);
    expect(find.textContaining('asked each time'), findsOneWidget);
    expect(find.textContaining('AB1234567'), findsNothing);
    await t.tap(find.byKey(const Key('add_saved')));
    await t.pumpAndSettle();
    await t.enterText(find.byKey(const Key('saved_label')), 'City');
    await t.enterText(find.byKey(const Key('saved_value')), 'Lahore');
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(find.text('City'), findsOneWidget);
    await t.tap(find.byKey(const Key('delete_saved_1')));
    await t.pumpAndSettle();
    expect(find.text('Phone number'), findsNothing);
    expect(log, contains('DELETE /form-automation/profile/1'));
  });
}

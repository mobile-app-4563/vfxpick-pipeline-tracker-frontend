import '../constants/api_constants.dart';
import '../models/domain_models.dart';
import 'api_controller.dart';

/// Teams API calls — artists grouped by department.
class TeamService {
  final ApiController _api = ApiController.instance;

  Future<Map<String, dynamic>> getMemberOptions() =>
      _api.get(ApiConstants.authOptions);

  Future<Map<String, dynamic>> getTeams({String? department}) => _api.get(
    ApiConstants.teams,
    queryParams: department != null ? {'department': department} : null,
  );

  Future<List<TeamMember>> getAllMembers() async {
    final response = await getTeams();
    final departments = (response['departments'] as List<dynamic>?) ?? const [];
    final members = <TeamMember>[];
    for (final department in departments) {
      if (department is! Map) continue;
      final departmentMembers = department['members'];
      if (departmentMembers is! List) continue;
      for (final member in departmentMembers) {
        if (member is Map) {
          members.add(TeamMember.fromJson(Map<String, dynamic>.from(member)));
        }
      }
    }
    return members;
  }

  Future<Map<String, dynamic>> addMember(Map<String, dynamic> body) =>
      _api.post(ApiConstants.teams, body);

  Future<Map<String, dynamic>> deleteMember(String userId) =>
      _api.delete(ApiConstants.teamMember(userId));

  Future<Map<String, dynamic>> updateMember(
    String userId,
    Map<String, dynamic> body,
  ) => _api.put(ApiConstants.teamMember(userId), body);
}

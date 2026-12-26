import 'package:flutter/material.dart';

import '../api_client.dart';
import '../credentials.dart';
import '../models.dart';
import 'console_tab.dart';
import 'files_tab.dart';
import 'overview_tab.dart';

class ServerDetailScreen extends StatefulWidget {
  final Credentials credentials;
  final PteroServer server;

  /// Overrides the API client all three tabs use, for widget tests (same role
  /// as the console tab's).
  final PterodactylApiClient? apiClient;
  const ServerDetailScreen(
      {super.key, required this.credentials, required this.server, this.apiClient});

  @override
  State<ServerDetailScreen> createState() => _ServerDetailScreenState();
}

class _ServerDetailScreenState extends State<ServerDetailScreen> with SingleTickerProviderStateMixin {
  late final TabController _tabController;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(widget.server.name),
        bottom: TabBar(
          controller: _tabController,
          isScrollable: true,
          tabAlignment: TabAlignment.center,
          tabs: const [Tab(text: 'Overview'), Tab(text: 'Console'), Tab(text: 'Files')],
        ),
      ),
      body: TabBarView(
        controller: _tabController,
        children: [
          OverviewTab(credentials: widget.credentials, server: widget.server, apiClient: widget.apiClient),
          ConsoleTab(
              credentials: widget.credentials,
              server: widget.server,
              tabController: _tabController,
              apiClient: widget.apiClient),
          FilesTab(
              credentials: widget.credentials,
              server: widget.server,
              tabController: _tabController,
              apiClient: widget.apiClient),
        ],
      ),
    );
  }
}

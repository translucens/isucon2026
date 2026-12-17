import { ApiClient } from "./ApiClient";

import React from "react";

import { ErrorMessage } from "./ErrorMessage";
import { EnvCheckStatus } from "../../proto/isuxportal/resources/env_check_pb";
import type { GetCurrentSessionResponse } from "../../proto/isuxportal/services/common/me_pb";

const stateMap = new Map([
  [null, { type: "", icon: "hourglass_top", desc: "状態取得中" }],
  [EnvCheckStatus.PREPARING, { type: "", icon: "hourglass_top", desc: "準備中" }],
  [
    EnvCheckStatus.NOT_STARTED,
    { type: "is-danger", icon: "cancel", desc: "確認が未完了です。下記の手順に従って競技環境の確認を行ってください。" },
  ],
  [
    EnvCheckStatus.CREATED_INSTANCE,
    {
      type: "is-danger",
      icon: "cancel",
      desc: "確認が未完了です。下記の手順の通りインスタンスへのSSH接続を行ってください。",
    },
  ],
  [
    EnvCheckStatus.DONE,
    { type: "is-info", icon: "check_circle", desc: "確認が完了しています。ご協力ありがとうございます。" },
  ],
] as const);

const FETCH_INFORMATION_INTERVAL = 60 * 1000; // 1min

export interface Props {
  session: GetCurrentSessionResponse;
  client: ApiClient;
}

export interface State {
  template: string;
  checkStatus: EnvCheckStatus | null;
  instanceIPs: string[];
  isFetching: boolean;
  intervalId: number | null;
  error: Error | null;
}

export class EnvCheck extends React.Component<Props, State> {
  constructor(props: Props) {
    super(props);
    this.state = {
      template: "",
      checkStatus: null,
      instanceIPs: [],
      isFetching: false,
      intervalId: null,
      error: null,
    };
  }

  public componentDidMount() {
    this.fetchEnvCheckInformation().then((status) => {
      if (status === EnvCheckStatus.PREPARING || status === EnvCheckStatus.DONE) return;

      const intervalId = setInterval(async () => {
        const status = await this.fetchEnvCheckInformation();
        if (status === EnvCheckStatus.DONE) {
          if (this.state.intervalId) {
            clearInterval(this.state.intervalId);
            this.setState({ intervalId: null });
          } else {
            console.warn("intervalId should exist here");
          }
        }
      }, FETCH_INFORMATION_INTERVAL) as unknown as number;
      this.setState({ intervalId });
    });
  }

  public componentWillUnmount() {
    if (this.state.intervalId) {
      clearInterval(this.state.intervalId);
    }
  }

  async fetchEnvCheckInformation() {
    if (!this.props.session.team) return;
    if (this.state.isFetching) return;
    this.setState({ isFetching: true });

    try {
      const info = await this.props.client.getEnvCheckInformation();
      this.setState({
        template: info.template,
        checkStatus: info.status,
        instanceIPs: info.instanceIps,
        isFetching: false,
      });
      return info.status;
    } catch (err) {
      this.setState({ error: err, isFetching: false });
    }
  }

  public render() {
    return (
      <>
        <header>
          <h1 className="title is-1">競技環境確認</h1>
        </header>
        <main className="mt-2">
          {this.renderError()}
          {this.renderMain()}
        </main>
      </>
    );
  }

  public renderError() {
    if (!this.state.error) return;
    return <ErrorMessage error={this.state.error} />;
  }

  public renderMain() {
    if (!this.props.session.team) {
      return <>未ログインです</>;
    }
    if (this.state.checkStatus === null || this.state.checkStatus === EnvCheckStatus.PREPARING) {
      return <section>{this.renderState()}</section>;
    }

    const templateBase64 = `data:text/plain,${encodeURIComponent(this.state.template ?? "")}`;

    return (
      <section>
        <p className="block">
          予選では各チームで Google Cloud プロジェクトを用意し、そのプロジェクト上に競技環境を構築して競技に参加します。また、この競技環境の構築には
          Terraform を利用します。予選実施前に実際に競技環境が用意できるかのチェックのため、以下の手順で競技環境確認を行ってください。
          <b>必ずSSHの接続まで</b>{" "}
          行ってください。すべてのインスタンスの起動確認と、いずれか1台へのSSH接続が成功すると確認完了になります。
        </p>
        {this.renderState()}
        {this.renderReloadButton()}
        <h2 className="title is-2">手順</h2>

        <h3 className="title is-3">1. テンプレートのダウンロード</h3>
        <div className="content">
          <p>
            テンプレートをダウンロードする。このテンプレートはチームごとに固有のものなので<b>共有厳禁</b>です。
          </p>
          <article className="message">
            <div className="message-body">
              このテンプレートでは Compute Engine インスタンス、VPC ネットワーク、サブネット、ファイアウォールルール、静的外部
              IP、および環境情報の取得に利用するサービスアカウントを作成します。サービスアカウントには Compute Engine
              リソースの閲覧権限（roles/compute.viewer）が付与されますが、不要な情報は取得いたしません。
            </div>
          </article>
          <a
            className={`button is-info ${this.state.template === "" ? "is-loading" : ""}`}
            href={templateBase64}
            download="envcheck.tf"
          >
            Terraform テンプレートをダウンロード
          </a>
        </div>

        <h3 className="title is-3">2. Terraform での環境作成</h3>
        <ol className="content ml-4" type="i">
          <li>
            <a href="https://console.cloud.google.com/?cloudshell=true" target="_blank" rel="noopener noreferrer">
              Google Cloud コンソール（Cloud Shell）
            </a>{" "}
            を開き、競技用の Google Cloud プロジェクトを選択する。
          </li>
          <li>
            Cloud Shell 上で作業ディレクトリを作成し、ダウンロードした <code>envcheck.tf</code> をアップロードする。
          </li>
          <li>
            Cloud Shell で以下を実行し、リソースを作成する（<code>&lt;PROJECT_ID&gt;</code> はご自身のプロジェクト ID に置き換えてください）。
            <pre>
              <code>{`terraform init\nterraform apply -var="project_id=<PROJECT_ID>"`}</code>
            </pre>
          </li>
        </ol>

        <h3 className="title is-3">3. インスタンスへのSSH</h3>
        <div className="content">
          <p>
            <code>terraform apply</code> の完了から約5分後、インスタンスが起動します。
            インスタンスの起動後、GitHubに登録してあるSSH鍵によりSSHができるようになるので、インスタンスに対してユーザー名「isucon」でSSHを行う。
          </p>
          {this.renderInstanceIPAndSSHCommand(this.state.instanceIPs[0] ?? "")}
        </div>

        <h3 className="title is-3">4. 状態の確認と環境の削除</h3>
        <p className="content">
          画面上部の状態が「完了」になっていることを確認する。完了になったら、Cloud Shell で{" "}
          <code>{`terraform destroy -var="project_id=<PROJECT_ID>"`}</code> を実行して環境を削除する。
          確認が完了しない場合は、Discordの#generalにてご連絡ください。
        </p>
      </section>
    );
  }

  renderState() {
    if (!stateMap.has(this.state.checkStatus)) {
      console.warn("Unexpected state:", this.state.checkStatus);
      return null;
    }

    const { type, icon, desc } = stateMap.get(this.state.checkStatus)!;
    return (
      <div className={`notification ${type}`}>
        <span className="icon-text">
          <span className="icon">
            <span className={"material-icons-outlined"}>{icon}</span>
          </span>
          <span>{desc}</span>
        </span>
      </div>
    );
  }

  onReloadButtonClick(event: React.MouseEvent<HTMLButtonElement>) {
    this.fetchEnvCheckInformation();
  }

  renderReloadButton() {
    return (
      <div className="is-flex is-flex-direction-row is-justify-content-flex-end">
        <button
          className={`button ${this.state.isFetching ? "is-loading" : ""}`}
          onClick={this.onReloadButtonClick.bind(this)}
        >
          <span className={"material-icons-outlined"}>refresh</span> 情報再取得
        </button>
      </div>
    );
  }

  selectAllText(event: React.MouseEvent<HTMLInputElement>) {
    if (event.target instanceof HTMLInputElement) {
      event.target.select();
    }
  }

  async onCopyInstanceIPButtonClick(ip: string, event: React.MouseEvent<HTMLButtonElement>) {
    event.preventDefault();

    if (!ip) return;
    await navigator.clipboard.writeText(ip);
  }

  async onCopySSHCommandButtonClick(ip: string, event: React.MouseEvent<HTMLButtonElement>) {
    event.preventDefault();

    if (!ip) return;
    await navigator.clipboard.writeText(this.getSSHCommand(ip));
  }

  private getSSHCommand(ip: string) {
    return `ssh -T isucon@${ip || "{IP_ADDRESS}"}`;
  }

  renderInstanceIPAndSSHCommand(ip: string) {
    const ipNotFetched = ip === "";

    return (
      <>
        <div className="field is-horizontal">
          <div className="field-label is-normal">
            <label className="label">IPアドレス</label>
          </div>
          <div className="field-body">
            <div className="field has-addons">
              <div className={`control ${ipNotFetched ? "is-loading" : ""}`}>
                <input
                  className="input"
                  type="text"
                  readOnly
                  disabled={ipNotFetched}
                  value={ip || "取得中"}
                  onClick={this.selectAllText.bind(this)}
                />
              </div>
              <div className="control">
                <button
                  className="button"
                  disabled={ipNotFetched}
                  onClick={this.onCopyInstanceIPButtonClick.bind(this, ip)}
                >
                  <span className="material-icons">content_copy</span>
                </button>
              </div>
            </div>
          </div>
        </div>
        <div className="field is-horizontal">
          <div className="field-label is-normal">
            <label className="label">SSHコマンド例</label>
          </div>
          <div className="field-body">
            <div className="field has-addons">
              <div className={`control ${ipNotFetched ? "is-loading" : ""}`}>
                <input
                  className="input"
                  type="text"
                  readOnly
                  disabled={ipNotFetched}
                  value={this.getSSHCommand(ip)}
                  onClick={this.selectAllText.bind(this)}
                />
              </div>
              <div className="control">
                <button
                  className="button"
                  disabled={ipNotFetched}
                  onClick={this.onCopySSHCommandButtonClick.bind(this, ip)}
                >
                  <span className="material-icons">content_copy</span>
                </button>
              </div>
            </div>
          </div>
        </div>
      </>
    );
  }
}

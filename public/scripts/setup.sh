#!/usr/bin/env bash
#
# setup.sh
#
# public/templates/init.yaml 과 public/templates/web_s3.yaml 의 내용을 스크립트에
# 그대로 포함(하드코딩)하여 "init" 스택을 먼저 생성한 뒤 "web-s3" 스택을 생성합니다.
#
# 사용법:
#   ./setup.sh
#
# 사전 준비물:
#   - AWS CLI v2 설치
#   - `aws configure` 등으로 유효한 AWS 자격 증명이 설정되어 있어야 함
#   - 이 워크샵은 us-east-1 (버지니아 북부) 리전에서만 동작합니다.
#
# 참고:
#   - EC2 / NAT Gateway / Lambda 등을 포함하고 있어 init 스택 생성이
#     완료될 때까지 최대 30~40분 정도 걸릴 수 있습니다.
#   - 두 스택 모두 --disable-rollback 옵션으로 생성합니다. 생성에 실패하면
#     롤백하지 않고 실패 상태(CREATE_FAILED)로 남습니다. 재생성하려면
#     기존 스택을 먼저 삭제해야 합니다.
#   - init, web-s3 스택이 모두 존재하면 S3 버킷을 비우고 삭제한 뒤
#     두 스택을 삭제하고 다시 생성합니다.

set -euo pipefail

STACK_NAME="init"
WEB_STACK_NAME="web-s3"
REGION="us-east-1"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATE_FILE="${SCRIPT_DIR}/.init.generated.yaml"
WEB_S3_TEMPLATE_FILE="${SCRIPT_DIR}/.web_s3.generated.yaml"

cleanup() {
  rm -f "${TEMPLATE_FILE}" "${WEB_S3_TEMPLATE_FILE}"
}
trap cleanup EXIT

echo "[1/6] 사전 점검 중..."

if ! command -v aws >/dev/null 2>&1; then
  echo "오류: AWS CLI가 설치되어 있지 않습니다. https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html 을 참고해 설치하세요." >&2
  exit 1
fi

if ! aws sts get-caller-identity >/dev/null 2>&1; then
  echo "오류: AWS 자격 증명을 확인할 수 없습니다. 'aws configure'로 자격 증명을 설정한 뒤 다시 실행하세요." >&2
  exit 1
fi

echo "[2/6] CloudFormation 템플릿(init.yaml, web_s3.yaml)을 생성합니다..."

cat <<'CFN_TEMPLATE_EOF' > "${TEMPLATE_FILE}"
Transform: AWS::LanguageExtensions
Parameters:
  Username:
    Type: String
    Default: gamelift
  WindowsServerAmiId:
    Type: AWS::SSM::Parameter::Value<AWS::EC2::Image::Id>
    Default: /aws/service/ami-windows-latest/Windows_Server-2025-Korean-Full-Base
  InboundFromAnywhere:
    Type: String
    Default: "True"
    AllowedValues: ["True", "False"]
    Description: SecurityGroup Inbound Rule (Source 0.0.0.0/0)
Conditions:
  SecurityGroupInboundFromAnywhere: !Equals [!Ref InboundFromAnywhere, "True"]

Mappings:
  AzMapping: 
    a:
      PublicSubnetCidr: 10.0.0.0/24
      PrivateSubnetCidr: 10.0.1.0/24
    b: 
      PublicSubnetCidr: 10.0.2.0/24
      PrivateSubnetCidr: 10.0.3.0/24
    c: 
      PublicSubnetCidr: 10.0.4.0/24
      PrivateSubnetCidr: 10.0.5.0/24

Resources:  
  KeyPair:
    Type: AWS::EC2::KeyPair
    Properties:
      KeyName: !Sub
        - "key-${Id}"
        - Id: !Select [3, !Split ['-', !Select [2, !Split ['/', !Ref AWS::StackId]]]]
  
  Vpc:
    Type: AWS::EC2::VPC
    Properties:
      CidrBlock: 10.0.0.0/16
      EnableDnsSupport: True
      EnableDnsHostnames: True
      Tags:
        - Key: Name
          Value: vpc
  InternetGateway:
    Type: AWS::EC2::InternetGateway
    Properties:
      Tags:
        - Key: Name
          Value: igw
  VpcInternetGatewayAttachment:
    Type: AWS::EC2::VPCGatewayAttachment
    Properties:
      InternetGatewayId: !Ref InternetGateway
      VpcId: !Ref Vpc

  # PublicSubnets
  Fn::ForEach::PublicSubnets:
    - Az
    - [a, c]
    - PublicSubnet${Az}:
        Type: AWS::EC2::Subnet
        Properties:
          AvailabilityZone: !Sub ${AWS::Region}${Az}
          CidrBlock: !FindInMap [AzMapping, !Ref Az, PublicSubnetCidr]
          MapPublicIpOnLaunch: true
          Tags:
            - Key: Name
              Value: !Sub public-subnet-${Az}
          VpcId: !Ref Vpc
      PublicSubnet${Az}RouteTableAssociation:
        Type: AWS::EC2::SubnetRouteTableAssociation
        Properties:
          RouteTableId: !Ref PublicSubnetRouteTable
          SubnetId:
            Ref: !Sub PublicSubnet${Az}
  PublicSubnetRouteTable:
    Type: AWS::EC2::RouteTable
    Properties:
      Tags:
        - Key: Name
          Value: public-rt
      VpcId: !Ref Vpc
  PublicSubnetRoute:
    Type: AWS::EC2::Route
    DependsOn:
      - VpcInternetGatewayAttachment
    Properties:
      DestinationCidrBlock: 0.0.0.0/0
      GatewayId: !Ref InternetGateway
      RouteTableId: !Ref PublicSubnetRouteTable
  
  # PrivateSubnets
  Fn::ForEach::PrivateSubnets:
    - Az
    - [a, c]
    - PrivateSubnet${Az}:
        Type: AWS::EC2::Subnet
        Properties:
          VpcId: !Ref Vpc
          CidrBlock: !FindInMap [AzMapping, !Ref Az, PrivateSubnetCidr]
          AvailabilityZone: !Sub ${AWS::Region}${Az}
          Tags:
            - Key: Name
              Value: !Sub private-subnet-${Az}
      PrivateSubnet${Az}RouteTable:
        Type: AWS::EC2::RouteTable
        Properties:
          VpcId: !Ref Vpc
          Tags:
            - Key: Name
              Value: !Sub private-rt-${Az}
      Natgateway${Az}ElasticIp:
        Type: AWS::EC2::EIP
      NatGateway${Az}:
        Type: AWS::EC2::NatGateway
        Properties:
          AllocationId: !GetAtt
            - !Sub Natgateway${Az}ElasticIp
            - AllocationId
          SubnetId:
            Ref: !Sub PublicSubnet${Az}
          Tags: 
            - Key : Name
              Value : !Sub natgw-${Az}
      PrivateSubnet${Az}RouteTableAssociation:
        Type: AWS::EC2::SubnetRouteTableAssociation
        Properties:
          RouteTableId:
            Ref: !Sub PrivateSubnet${Az}RouteTable
          SubnetId: 
            Ref: !Sub PrivateSubnet${Az}
      PrivateSubnet${Az}Route:
        Type: AWS::EC2::Route
        Properties:
          DestinationCidrBlock: 0.0.0.0/0
          NatGatewayId:
            Ref: !Sub NatGateway${Az}
          RouteTableId:
            Ref: !Sub PrivateSubnet${Az}RouteTable
  
  GameSourceS3Bucket:
    Type: AWS::S3::Bucket
    DeletionPolicy: Delete
    UpdateReplacePolicy: Delete
    Properties:
      PublicAccessBlockConfiguration:
        BlockPublicAcls: false
        BlockPublicPolicy: false
        IgnorePublicAcls: false
        RestrictPublicBuckets: false
  GameSourceS3BucketPolicy:
    Type: AWS::S3::BucketPolicy
    Properties:
      PolicyDocument:
        Id: GameSourceS3BucketPolicy
        Version: 2012-10-17
        Statement:
          - Effect: Allow
            Principal: "*"
            Action: s3:GetObject
            Resource: !Sub ${GameSourceS3Bucket.Arn}/client.zip
      Bucket: !Ref GameSourceS3Bucket
  
  GomokuRanking:
    Type: AWS::ElastiCache::CacheCluster
    DeletionPolicy: Delete
    UpdateReplacePolicy: Delete
    Properties:
      ClusterName: GomokuRanking
      Port: 6379
      CacheNodeType: cache.r7g.large
      Engine: redis
      EngineVersion: 7.1
      NumCacheNodes: 1
      CacheSubnetGroupName: !Ref GomokuRankingSubnetGroup
      VpcSecurityGroupIds:
        - !GetAtt GomokuDefault.GroupId
  GomokuRankingSubnetGroup:
    Type: AWS::ElastiCache::SubnetGroup
    Properties:
      Description: Subnet Group
      SubnetIds: 
        - !Ref PublicSubneta
        - !Ref PublicSubnetc
        - !Ref PrivateSubneta
        - !Ref PrivateSubnetc
  
  GomokuDefault:
    Type: AWS::EC2::SecurityGroup
    Properties:
      GroupName: GomokuDefault
      GroupDescription: Security Group for Gomoku Resources
      VpcId: !Ref Vpc
  GomokuDefaultIngress:
    Type: AWS::EC2::SecurityGroupIngress
    Properties:
      GroupId: !GetAtt GomokuDefault.GroupId
      IpProtocol: tcp
      FromPort: 0
      ToPort: 65535
      SourceSecurityGroupId: !GetAtt GomokuDefault.GroupId
  
  GameResultQueue:
    Type: AWS::SQS::Queue
    DeletionPolicy: Delete
    UpdateReplacePolicy: Delete
    Properties:
      QueueName: game-result-queue
      VisibilityTimeout: 60
  
  GameLiftPolicy:
    Type: AWS::IAM::Policy
    Properties:
      PolicyName: GameLiftPolicy
      PolicyDocument:
        Version: '2012-10-17'
        Statement:
          - Effect: Allow
            Action:
              - gamelift:*
            Resource: '*'
      Roles:
        - !Ref GomokuGameSqsProcess
        - !Ref GomokuGameMatchRequest
        - !Ref GomokuGameMatchStatus
  
  GomokuGameSqsProcess:
    Type: AWS::IAM::Role
    Properties:
      AssumeRolePolicyDocument:
        Version: '2012-10-17'
        Statement:
          - Effect: Allow
            Principal:
              Service:
                - lambda.amazonaws.com
            Action:
              - sts:AssumeRole
      ManagedPolicyArns:
        - arn:aws:iam::aws:policy/AmazonSQSFullAccess
        - arn:aws:iam::aws:policy/AmazonDynamoDBFullAccess
        - arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole
  
  GomokuGameRankUpdate:
    Type: AWS::IAM::Role
    Properties:
      AssumeRolePolicyDocument:
        Version: '2012-10-17'
        Statement:
          - Effect: Allow
            Principal:
              Service:
                - lambda.amazonaws.com
            Action:
              - sts:AssumeRole
      ManagedPolicyArns:
        - arn:aws:iam::aws:policy/AmazonVPCFullAccess
        - arn:aws:iam::aws:policy/AmazonDynamoDBFullAccess
        - arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole

  GomokuGameRankReader:
    Type: AWS::IAM::Role
    Properties:
      AssumeRolePolicyDocument:
        Version: '2012-10-17'
        Statement:
          - Effect: Allow
            Principal:
              Service:
                - lambda.amazonaws.com
            Action:
              - sts:AssumeRole
      ManagedPolicyArns:
        - arn:aws:iam::aws:policy/AmazonVPCFullAccess
        - arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole

  GomokuGameMatchStatus:
    Type: AWS::IAM::Role
    Properties:
      AssumeRolePolicyDocument:
        Version: '2012-10-17'
        Statement:
          - Effect: Allow
            Principal:
              Service:
                - lambda.amazonaws.com
            Action:
              - sts:AssumeRole
      ManagedPolicyArns:
        - arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole
        - arn:aws:iam::aws:policy/AmazonDynamoDBFullAccess

  GomokuGameMatchRequest:
    Type: AWS::IAM::Role
    Properties:
      AssumeRolePolicyDocument:
        Version: '2012-10-17'
        Statement:
          - Effect: Allow
            Principal:
              Service:
                - lambda.amazonaws.com
            Action:
              - sts:AssumeRole
      ManagedPolicyArns:
        - arn:aws:iam::aws:policy/AmazonDynamoDBFullAccess
        - arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole

  GomokuGameLiftFleetRole:
    Type: AWS::IAM::Role
    Properties:
      AssumeRolePolicyDocument:
        Version: '2012-10-17'
        Statement:
          - Effect: Allow
            Principal:
              Service:
                - gamelift.amazonaws.com
            Action:
              - sts:AssumeRole
      ManagedPolicyArns:
        - arn:aws:iam::aws:policy/AmazonSQSFullAccess
  
  GomokuGameMatchEvent:
    Type: AWS::IAM::Role
    Properties:
      AssumeRolePolicyDocument:
        Version: '2012-10-17'
        Statement:
          - Effect: Allow
            Principal:
              Service:
                - lambda.amazonaws.com
            Action:
              - sts:AssumeRole
      ManagedPolicyArns:
        - arn:aws:iam::aws:policy/AmazonDynamoDBFullAccess
        - arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole

  GameSqsProcess:
    Type: AWS::Lambda::Function
    DependsOn:
      - WindowsEc2
    Properties:
      FunctionName: game-sqs-process
      Runtime: python3.13
      Handler: GameResultProcessing.lambda_handler
      Role: !GetAtt GomokuGameSqsProcess.Arn
      Code:
        S3Bucket: !Ref GameSourceS3Bucket
        S3Key: Lambda/code.zip
      Timeout: 60
  GameSqsProcessSqsTrigger:
    Type: AWS::Lambda::EventSourceMapping
    Properties:
      EventSourceArn: !GetAtt GameResultQueue.Arn
      FunctionName: !GetAtt GameSqsProcess.Arn

  GameRankUpdate:
    Type: AWS::Lambda::Function
    DependsOn:
      - WindowsEc2
    Properties:
      FunctionName: game-rank-update
      Runtime: python3.13
      Handler: Scoring.handler
      Role: !GetAtt GomokuGameRankUpdate.Arn
      Code:
        S3Bucket: !Ref GameSourceS3Bucket
        S3Key: Lambda/code.zip
      Timeout: 60
      Environment:
        Variables: 
          REDIS: !GetAtt GomokuRanking.RedisEndpoint.Address
      VpcConfig:
        SecurityGroupIds: 
          - !GetAtt GomokuDefault.GroupId
        SubnetIds: 
          - !Ref PublicSubneta
          - !Ref PublicSubnetc
          - !Ref PrivateSubneta
          - !Ref PrivateSubnetc
  GameRankUpdateDynamoDbTrigger:
    Type: AWS::Lambda::EventSourceMapping
    Properties:
      EventSourceArn: !GetAtt GomokuPlayerInfo.StreamArn
      FunctionName: !GetAtt GameRankUpdate.Arn
      StartingPosition: TRIM_HORIZON

  GameRankReader:
    Type: AWS::Lambda::Function
    DependsOn:
      - WindowsEc2
    Properties:
      FunctionName: game-rank-reader
      Runtime: python3.13
      Handler: GetRank.handler
      Role: !GetAtt GomokuGameRankReader.Arn
      Code:
        S3Bucket: !Ref GameSourceS3Bucket
        S3Key: Lambda/code.zip
      Timeout: 60
      Environment:
        Variables: 
          REDIS: !GetAtt GomokuRanking.RedisEndpoint.Address
      VpcConfig:
        SecurityGroupIds: 
          - !GetAtt GomokuDefault.GroupId
        SubnetIds: 
          - !Ref PublicSubneta
          - !Ref PublicSubnetc
          - !Ref PrivateSubneta
          - !Ref PrivateSubnetc
  GameRankReaderPermission:
    Type: AWS::Lambda::Permission
    Properties:
      Action: lambda:InvokeFunction
      FunctionName: !Ref GameRankReader
      Principal: apigateway.amazonaws.com
      SourceAccount: !Ref AWS::AccountId
      SourceArn: !Sub arn:aws:execute-api:${AWS::Region}:${AWS::AccountId}:${GomokuAPI}/*/GET/ranking

  GameMatchRequest:
    Type: AWS::Lambda::Function
    DependsOn:
      - WindowsEc2
    Properties:
      FunctionName: game-match-request
      Runtime: python3.13
      Handler: MatchRequest.lambda_handler
      Role: !GetAtt GomokuGameMatchRequest.Arn
      Code:
        S3Bucket: !Ref GameSourceS3Bucket
        S3Key: Lambda/code.zip
      Timeout: 60
  GameMatchRequestPermission:
    Type: AWS::Lambda::Permission
    Properties:
      Action: lambda:InvokeFunction
      FunctionName: !Ref GameMatchRequest
      Principal: apigateway.amazonaws.com
      SourceAccount: !Ref AWS::AccountId
      SourceArn: !Sub arn:aws:execute-api:${AWS::Region}:${AWS::AccountId}:${GomokuAPI}/*/POST/matchrequest

  GameMatchStatus:
    Type: AWS::Lambda::Function
    DependsOn:
      - WindowsEc2
    Properties:
      FunctionName: game-match-status
      Runtime: python3.13
      Handler: MatchStatus.lambda_handler
      Role: !GetAtt GomokuGameMatchStatus.Arn
      Code:
        S3Bucket: !Ref GameSourceS3Bucket
        S3Key: Lambda/code.zip
      Timeout: 60
  GameMatchStatusPermission:
    Type: AWS::Lambda::Permission
    Properties:
      Action: lambda:InvokeFunction
      FunctionName: !Ref GameMatchStatus
      Principal: apigateway.amazonaws.com
      SourceAccount: !Ref AWS::AccountId
      SourceArn: !Sub arn:aws:execute-api:${AWS::Region}:${AWS::AccountId}:${GomokuAPI}/*/POST/matchstatus

  GameMatchEvent:
    Type: AWS::Lambda::Function
    DependsOn:
      - WindowsEc2
    Properties:
      FunctionName: game-match-event
      Runtime: python3.13
      Handler: MatchEvent.lambda_handler
      Role: !GetAtt GomokuGameMatchEvent.Arn
      Code:
        S3Bucket: !Ref GameSourceS3Bucket
        S3Key: Lambda/code.zip
      Timeout: 60
  GameMatchEventPermission:
    Type: AWS::Lambda::Permission
    Properties:
      FunctionName: !GetAtt GameMatchEvent.Arn
      Action: lambda:InvokeFunction
      Principal: sns.amazonaws.com
      SourceArn: !Ref SnsTopic
  SnsTopic:
    Type: AWS::SNS::Topic
    Properties:
      TopicName: gomoku-match-topic
  SnsTopicAccessPolicy:
    Type: AWS::SNS::TopicPolicy
    Properties:
      PolicyDocument:
        Version: 2012-10-17
        Id: SnsTopicPolicy
        Statement: 
          - Sid: AllowSnsActions
            Effect: Allow
            Principal:
              AWS: "*"
            Action:
              - SNS:GetTopicAttributes
              - SNS:SetTopicAttributes
              - SNS:AddPermission
              - SNS:RemovePermission
              - SNS:DeleteTopic
              - SNS:Subscribe
              - SNS:ListSubscriptionsByTopic
              - SNS:Publish
            Resource: !Sub arn:aws:sns:${AWS::Region}:${AWS::AccountId}:${SnsTopic.TopicName}
            Condition:
              StringEquals:
                AWS:SourceOwner: !Ref AWS::AccountId
          - Sid: AllowSnsPublish
            Effect: Allow
            Principal:
              Service: gamelift.amazonaws.com
            Action: SNS:Publish
            Resource: !Sub arn:aws:sns:${AWS::Region}:${AWS::AccountId}:${SnsTopic.TopicName}
      Topics: 
        - !Ref SnsTopic
  SnsSubscription:
    Type: AWS::SNS::Subscription
    Properties:
      Protocol: lambda
      Endpoint: !GetAtt GameMatchEvent.Arn
      TopicArn: !Ref SnsTopic

  GomokuAPI:
    Type: AWS::ApiGateway::RestApi
    Properties:
      Name: GomokuAPI
      EndpointConfiguration:
        Types:
          - REGIONAL
  GomokuAPIRankingResource:
    Type: AWS::ApiGateway::Resource
    Properties:
      RestApiId: !Ref GomokuAPI
      ParentId: !GetAtt GomokuAPI.RootResourceId
      PathPart: ranking
  GomokuAPIRankingGet:
    Type: AWS::ApiGateway::Method
    Properties:
      AuthorizationType: NONE
      HttpMethod: GET
      Integration:
        Type: AWS
        IntegrationHttpMethod: POST
        Uri: !Sub arn:aws:apigateway:${AWS::Region}:lambda:path/2015-03-31/functions/${GameRankReader.Arn}/invocations
        IntegrationResponses:
          - StatusCode: 200
            ResponseParameters:
              method.response.header.Access-Control-Allow-Origin: '''*'''
            ResponseTemplates:
              application/json: ''
      MethodResponses:
        - ResponseModels: 
            application/json: Empty
          ResponseParameters: 
            method.response.header.Access-Control-Allow-Origin: true
          StatusCode: 200
      ResourceId: !Ref GomokuAPIRankingResource
      RestApiId: !Ref GomokuAPI
  GomokuAPIRankingOptions:
    Type: AWS::ApiGateway::Method
    Properties:
      AuthorizationType: NONE
      HttpMethod: OPTIONS
      Integration:
        Type: MOCK
        IntegrationHttpMethod: OPTIONS
        RequestTemplates:
          application/json: '{"statusCode": 200}'
        IntegrationResponses:
          - StatusCode: 200
            ResponseParameters:
              method.response.header.Access-Control-Allow-Headers: '''Content-Type,X-Amz-Date,Authorization,X-Api-Key,X-Amz-Security-Token'''
              method.response.header.Access-Control-Allow-Methods: '''GET,OPTIONS'''
              method.response.header.Access-Control-Allow-Origin: '''*'''
      MethodResponses:
        - ResponseModels: 
            application/json: Empty
          ResponseParameters: 
            method.response.header.Access-Control-Allow-Headers: true
            method.response.header.Access-Control-Allow-Methods: true
            method.response.header.Access-Control-Allow-Origin: true
          StatusCode: 200
      ResourceId: !Ref GomokuAPIRankingResource
      RestApiId: !Ref GomokuAPI
  GomokuAPIMatchRequestResource:
    Type: AWS::ApiGateway::Resource
    Properties:
      RestApiId: !Ref GomokuAPI
      ParentId: !GetAtt GomokuAPI.RootResourceId
      PathPart: matchrequest
  GomokuAPIMatchRequestPost:
    Type: AWS::ApiGateway::Method
    Properties:
      AuthorizationType: NONE
      HttpMethod: POST
      Integration:
        Type: AWS
        IntegrationHttpMethod: POST
        Uri: !Sub arn:aws:apigateway:${AWS::Region}:lambda:path/2015-03-31/functions/${GameMatchRequest.Arn}/invocations
        IntegrationResponses:
          - StatusCode: 200
            ResponseParameters:
              method.response.header.Access-Control-Allow-Origin: '''*'''
            ResponseTemplates:
              application/json: ''
      MethodResponses:
        - ResponseModels: 
            application/json: Empty
          ResponseParameters: 
            method.response.header.Access-Control-Allow-Origin: true
          StatusCode: 200
      ResourceId: !Ref GomokuAPIMatchRequestResource
      RestApiId: !Ref GomokuAPI
  GomokuAPIMatchRequestOptions:
    Type: AWS::ApiGateway::Method
    Properties:
      AuthorizationType: NONE
      HttpMethod: OPTIONS
      Integration:
        Type: MOCK
        IntegrationHttpMethod: OPTIONS
        RequestTemplates:
          application/json: '{"statusCode": 200}'
        IntegrationResponses:
          - StatusCode: 200
            ResponseParameters:
              method.response.header.Access-Control-Allow-Headers: '''Content-Type,X-Amz-Date,Authorization,X-Api-Key,X-Amz-Security-Token'''
              method.response.header.Access-Control-Allow-Methods: '''POST,OPTIONS'''
              method.response.header.Access-Control-Allow-Origin: '''*'''
      MethodResponses:
        - ResponseModels: 
            application/json: Empty
          ResponseParameters: 
            method.response.header.Access-Control-Allow-Headers: true
            method.response.header.Access-Control-Allow-Methods: true
            method.response.header.Access-Control-Allow-Origin: true
          StatusCode: 200
      ResourceId: !Ref GomokuAPIMatchRequestResource
      RestApiId: !Ref GomokuAPI
  GomokuAPIMatchStatusResource:
    Type: AWS::ApiGateway::Resource
    Properties:
      RestApiId: !Ref GomokuAPI
      ParentId: !GetAtt GomokuAPI.RootResourceId
      PathPart: matchstatus
  GomokuAPIMatchStatusPost:
    Type: AWS::ApiGateway::Method
    Properties:
      AuthorizationType: NONE
      HttpMethod: POST
      Integration:
        Type: AWS
        IntegrationHttpMethod: POST
        Uri: !Sub arn:aws:apigateway:${AWS::Region}:lambda:path/2015-03-31/functions/${GameMatchStatus.Arn}/invocations
        IntegrationResponses:
          - StatusCode: 200
            ResponseParameters:
              method.response.header.Access-Control-Allow-Origin: '''*'''
            ResponseTemplates:
              application/json: ''
      MethodResponses:
        - ResponseModels: 
            application/json: Empty
          ResponseParameters: 
            method.response.header.Access-Control-Allow-Origin: true
          StatusCode: 200
      ResourceId: !Ref GomokuAPIMatchStatusResource
      RestApiId: !Ref GomokuAPI
  GomokuAPIMatchStatusOptions:
    Type: AWS::ApiGateway::Method
    Properties:
      AuthorizationType: NONE
      HttpMethod: OPTIONS
      Integration:
        Type: MOCK
        IntegrationHttpMethod: OPTIONS
        RequestTemplates:
          application/json: '{"statusCode": 200}'
        IntegrationResponses:
          - StatusCode: 200
            ResponseParameters:
              method.response.header.Access-Control-Allow-Headers: '''Content-Type,X-Amz-Date,Authorization,X-Api-Key,X-Amz-Security-Token'''
              method.response.header.Access-Control-Allow-Methods: '''POST,OPTIONS'''
              method.response.header.Access-Control-Allow-Origin: '''*'''
      MethodResponses:
        - ResponseModels: 
            application/json: Empty
          ResponseParameters: 
            method.response.header.Access-Control-Allow-Headers: true
            method.response.header.Access-Control-Allow-Methods: true
            method.response.header.Access-Control-Allow-Origin: true
          StatusCode: 200
      ResourceId: !Ref GomokuAPIMatchStatusResource
      RestApiId: !Ref GomokuAPI
  GomokuAPIDeployment:
    Type: AWS::ApiGateway::Deployment
    DependsOn:
      - GomokuAPIRankingGet
      - GomokuAPIRankingOptions
      - GomokuAPIMatchRequestPost
      - GomokuAPIMatchRequestOptions
      - GomokuAPIMatchStatusPost
      - GomokuAPIMatchStatusOptions
    Properties:
      RestApiId: !Ref GomokuAPI
      StageName: prod

  GameLiftBuildRole:
    Type: AWS::IAM::Role
    Properties:
      AssumeRolePolicyDocument:
        Version: 2012-10-17
        Statement:
          - Effect: Allow
            Principal:
              Service:
                - cloudformation.amazonaws.com
                - gamelift.amazonaws.com
            Action: sts:AssumeRole
      Policies:
        - PolicyName: GameLiftBuildPolicy
          PolicyDocument:
            Version: 2012-10-17
            Statement:
              - Effect: Allow
                Action:
                  - s3:GetObject
                  - s3:GetObjectVersion
                  - s3:*Object*
                Resource:
                  - !Sub ${GameSourceS3Bucket.Arn}/*
  
  WindowsEc2:
    Type: AWS::EC2::Instance
    CreationPolicy:
      ResourceSignal:
        Count: '1'                
        Timeout: PT30M
    Properties:
      ImageId: !Ref WindowsServerAmiId
      InstanceType: m5.2xlarge
      KeyName: !Ref KeyPair
      NetworkInterfaces: 
        - AssociatePublicIpAddress: True
          DeviceIndex: 0
          SubnetId: !Ref PublicSubneta
          GroupSet: 
            - !Ref WindowsEc2SecurityGroup
      BlockDeviceMappings:
        - DeviceName: /dev/sda1
          Ebs:
            VolumeType: gp3
            VolumeSize: 100
            DeleteOnTermination: true
            Encrypted: false
      Tags: 
        - Key: Name
          Value: windows
      IamInstanceProfile: !Ref WindowsEc2InstanceProfile
      UserData: 
        # C:\Windows\System32\config\systemprofile\AppData\Local\Temp
        Fn::Base64: !Sub |
          <powershell>
          $ErrorActionPreference = "Continue"
          $ProgressPreference = "SilentlyContinue"
          $LogFile = "C:\ProgramData\GameliftWorkshop\setup.log"
          New-Item -ItemType Directory -Path "C:\ProgramData\GameliftWorkshop" -Force

          function Write-Log {
              param([string]$Message)
              $Timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
              $LogMessage = "[$Timestamp] $Message"
              Write-Host $LogMessage
              Add-Content -Path $LogFile -Value $LogMessage -ErrorAction SilentlyContinue
          }

          Write-Log "Starting Gamelift Workshop Windows Setup"

          try {
              # Install AWS PowerShell Module
              Install-PackageProvider -Name NuGet -MinimumVersion 2.8.5.201 -Force -Scope AllUsers
              Install-Module -Name AWS.Tools.SecretsManager -Force -AllowClobber -Scope AllUsers
              Import-Module AWS.Tools.SecretsManager -Force
              Set-DefaultAWSRegion -Region ${AWS::Region}

              $SecretValue = Get-SECSecretValue -SecretId ${WindowsUserPassword.Id} -Region ${AWS::Region}
              $WorkshopPassword = ($SecretValue.SecretString | ConvertFrom-Json).password
              Write-Log "Password Retrieved"

              Write-Log "Restricting dynamic port range to 49152-60000"
              netsh int ipv4 set dynamicport tcp start=49152 num=10849
              netsh int ipv6 set dynamicport tcp start=49152 num=10849

              # Enable RDP
              Write-Log "Configuring RDP"
              Set-ItemProperty -Path 'HKLM:\System\CurrentControlSet\Control\Terminal Server' -Name "fDenyTSConnections" -Value 0 -Force
              Set-Service -Name "TermService" -StartupType Automatic
              Start-Service -Name "TermService" -ErrorAction SilentlyContinue
              netsh advfirewall firewall set rule group="Remote Desktop" new enable=yes

              # Create Workshop User
              Write-Log "Creating Workshop User"
              Remove-LocalUser -Name "${Username}" -ErrorAction SilentlyContinue
              $Password = ConvertTo-SecureString $WorkshopPassword -AsPlainText -Force
              $User = New-LocalUser -Name "${Username}" -Password $Password -FullName "Workshop User" -PasswordNeverExpires -AccountNeverExpires
              Add-LocalGroupMember -Group "Administrators" -Member "${Username}" -ErrorAction SilentlyContinue
              Add-LocalGroupMember -Group "Remote Desktop Users" -Member "${Username}" -ErrorAction SilentlyContinue

              # Setup Directories - Enhanced domain handling
              Write-Log "Finding Workshop User Profile"
              $UserProfiles = Get-WmiObject -Class Win32_UserProfile | Where-Object {
                  $_.LocalPath -like "*${Username}*" -and
                  $_.LocalPath -notlike "*.bak" -and
                  $_.LocalPath -notlike "*temp*"
              }

              if ($UserProfiles) {
                  # Find workshop.ComputerName Pattern Specifically
                  $ComputerName = $env:COMPUTERNAME
                  $PreferredPattern = "${Username}.$ComputerName"

                  $PreferredProfile = $UserProfiles | Where-Object {$_.LocalPath -like "*$PreferredPattern*" -and $_.LocalPath -notlike "*.000" -and $_.LocalPath -notlike "*.001"}

                  if ($PreferredProfile) {
                      $UserProfilePath = $PreferredProfile[0].LocalPath
                      Write-Log "Selected Preferred Profile: $UserProfilePath"
                  } else {
                      # Fallback to the shortest Path
                      $UserProfilePath = ($UserProfiles.LocalPath | Sort-Object Length)[0]
                      Write-Log "Selected Fallback Profile: $UserProfilePath"
                  }

                  # Log all found Profiles for Debugging
                  foreach ($profile in $UserProfiles) {
                      Write-Log "Found ${Username} Profile: $($profile.LocalPath)"
                  }
              } else {
                  # Deterministically Construct workshop.ComputerName Path
                  $ComputerName = $env:COMPUTERNAME
                  $UserProfilePath = "C:\Users\${Username}.$ComputerName"
                  Write-Log "Using Constructed Path: $UserProfilePath"
              }

              $WorkshopDir = "C:\ProgramData\GameliftWorkshop"
              $TempDir = "$WorkshopDir\temp"
              New-Item -ItemType Directory -Path $TempDir -Force

              # Install Chocolatey
              Write-Log "Installing Chocolatey"
              Set-ExecutionPolicy Bypass -Scope Process -Force
              [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor 3072
              iex ((New-Object System.Net.WebClient).DownloadString('https://community.chocolatey.org/install.ps1'))

              Write-Log "Installing Git"
              choco install git -y

              Write-Log "Installing AWS CLI"
              choco install awscli -y

              Write-Log "Installing Python 3.14"
              choco install python314 -y

              # Refresh Environment Variables after Installations
              $env:Path = [System.Environment]::GetEnvironmentVariable("Path","Machine") + ";" + [System.Environment]::GetEnvironmentVariable("Path","User")

              try {
                  $awsVersion = aws --version
                  Write-Log "AWS CLI Installed: $awsVersion"
              } catch {
                  Write-Log "AWS CLI Verification Failed"
              }

              # Set Permissions
              icacls $WorkshopDir /grant "${Username}:F" /T /Q
              if (Test-Path $UserProfilePath) {
                  icacls "$UserProfilePath" /grant "${Username}:F" /T /Q
              }

              $maxRetries = 10
              $retryCount = 0
              do {
                  Start-Sleep -Seconds 3
                  $env:Path = [System.Environment]::GetEnvironmentVariable("Path","Machine") + ";" + [System.Environment]::GetEnvironmentVariable("Path","User")
                  $gitAvailable = Get-Command git -ErrorAction SilentlyContinue
                  $retryCount++
              } while (-not $gitAvailable -and $retryCount -lt $maxRetries)

              if ($gitAvailable) {
                  $gitVersion = git --version
                  Write-Log "Git installed: $gitVersion"
                  Set-Location $WorkshopDir
                  git clone https://github.com/iamhansko/aws-gamelift-sample.git
              } else {
                  Write-Log "Git Unavailable"
              }

              Set-Location $WorkshopDir\aws-gamelift-sample
              @'
          [config]
          GAME_PORT = 0
          # GameResult SQS
          SQS_REGION = ${AWS::Region}
          SQS_ENDPOINT = ${GameResultQueue.QueueUrl}
          ROLE_ARN = ${GomokuGameLiftFleetRole.Arn}
          '@ | Out-File -FilePath $WorkshopDir\aws-gamelift-sample\bin\FlexMatch\config.ini -Encoding ascii
              @'
          [config]
          GAME_PORT = 0
          # GameResult SQS
          SQS_REGION = ${AWS::Region}
          SQS_ENDPOINT = ${GameResultQueue.QueueUrl}
          ROLE_ARN = ${GomokuGameLiftFleetRole.Arn}
          '@ | Out-File -FilePath $WorkshopDir\aws-gamelift-sample\bin\FlexMatch\GomokuServer\Binaries\Win64\config.ini -Encoding ascii
              Set-Location $WorkshopDir\aws-gamelift-sample\bin\FlexMatch\GomokuServer
              Compress-Archive -Path .\* -DestinationPath .\server.zip -Force
              aws s3 cp .\server.zip s3://${GameSourceS3Bucket}/server.zip
              Set-Location $WorkshopDir\aws-gamelift-sample
              aws s3 cp --recursive $WorkshopDir\aws-gamelift-sample s3://${GameSourceS3Bucket}

              Set-Location $WorkshopDir\aws-gamelift-sample\bin\FlexMatch

              @'
          [config]
          MATCH_SERVER_API = https://${GomokuAPI}.execute-api.${AWS::Region}.amazonaws.com/prod
          PLAYER_NAME = Amazonian
          PLAYER_PASSWD = simplepw00
          '@ | Out-File -FilePath $WorkshopDir\aws-gamelift-sample\bin\FlexMatch\Client_player1\config.ini -Encoding ascii

              @'
          [config]
          MATCH_SERVER_API = https://${GomokuAPI}.execute-api.${AWS::Region}.amazonaws.com/prod
          PLAYER_NAME = Ahro
          PLAYER_PASSWD = simplepw00
          '@ | Out-File -FilePath $WorkshopDir\aws-gamelift-sample\bin\FlexMatch\Client_player2\config.ini -Encoding ascii

              Compress-Archive -Path $WorkshopDir\aws-gamelift-sample\bin\FlexMatch\Client_player1, $WorkshopDir\aws-gamelift-sample\bin\FlexMatch\Client_player2 -DestinationPath "$WorkshopDir\aws-gamelift-sample\client.zip" -Force
              aws s3 cp "$WorkshopDir\aws-gamelift-sample\client.zip" s3://${GameSourceS3Bucket}/client.zip

              Write-Log "Creating Workshop User Logon Script"
              $LogonScript = '# Workshop User First Logon Setup' + "`n"
              $LogonScript += '$LogFile = "C:\ProgramData\GameliftWorkshop\logon.log"' + "`n"
              $LogonScript += 'function Write-LogonLog { param([string]$Message); Add-Content -Path $LogFile -Value "[$((Get-Date))] $Message" }' + "`n"
              $LogonScript += '$DesktopPath = [Environment]::GetFolderPath("Desktop")' + "`n"
              $LogonScript += 'Write-LogonLog "Desktop path: $DesktopPath"' + "`n"
              $LogonScript += '$GameClientPath = "C:\ProgramData\GameliftWorkshop\aws-gamelift-sample\bin\FlexMatch"' + "`n"
              $LogonScript += '$WshShell = New-Object -comObject WScript.Shell' + "`n"
              $LogonScript += 'if (Test-Path "C:\ProgramData\GameliftWorkshop\aws-gamelift-sample\bin\FlexMatch\Client_player1") {' + "`n"
              $LogonScript += '    $GameClient1Shortcut = $WshShell.CreateShortcut("$DesktopPath\Game Client 1.lnk")' + "`n"
              $LogonScript += '    $GameClient1Shortcut.TargetPath = "$GameClientPath\Client_player1"' + "`n"
              $LogonScript += '    $GameClient1Shortcut.Save()' + "`n"
              $LogonScript += '    Write-LogonLog "Game Client 1 Shortcut Created"' + "`n"
              $LogonScript += '}' + "`n"
              $LogonScript += 'if (Test-Path "C:\ProgramData\GameliftWorkshop\aws-gamelift-sample\bin\FlexMatch\Client_player2") {' + "`n"
              $LogonScript += '    $GameClient2Shortcut = $WshShell.CreateShortcut("$DesktopPath\Game Client 2.lnk")' + "`n"
              $LogonScript += '    $GameClient2Shortcut.TargetPath = "$GameClientPath\Client_player2"' + "`n"
              $LogonScript += '    $GameClient2Shortcut.Save()' + "`n"
              $LogonScript += '    Write-LogonLog "Game Client 2 Shortcut Created"' + "`n"
              $LogonScript += '}' + "`n"
              $LogonScript += 'Write-LogonLog "Workshop User Setup Completed"' + "`n"
              $LogonScript += 'Remove-Item $MyInvocation.MyCommand.Path -Force' + "`n"

              $LogonScriptPath = "C:\ProgramData\GameliftWorkshop\${Username}-setup.ps1"
              Set-Content -Path $LogonScriptPath -Value $LogonScript
              $LogonKey = "HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Run"
              Set-ItemProperty -Path $LogonKey -Name "WorkshopSetup" -Value "powershell.exe -ExecutionPolicy Bypass -File `"$LogonScriptPath`"" -Force
          } catch {
              Write-Log "Setup Failed: $($_.Exception.Message)"
              cfn-signal --success false --stack ${AWS::StackName} --resource WindowsEc2 --region ${AWS::Region}
              throw
          }

          cfn-signal --success true --stack ${AWS::StackName} --resource WindowsEc2 --region ${AWS::Region}
          </powershell>
  WindowsEc2SecurityGroup:
    Type: AWS::EC2::SecurityGroup
    Properties:
      GroupDescription: Security Group
      GroupName: windows-sg
      VpcId: !Ref Vpc
      SecurityGroupIngress:
        !If [SecurityGroupInboundFromAnywhere, [{
          "IpProtocol": "tcp",
          "FromPort": 3389,
          "ToPort": 3389,
          "CidrIp": "0.0.0.0/0"
        }], []]
      Tags:
        - Key: Name
          Value: windows-sg
  WindowsEc2IamRole:
    Type: AWS::IAM::Role
    Properties:
      AssumeRolePolicyDocument:
        Version: 2012-10-17
        Statement:
          - Effect: Allow
            Principal:
              Service:
                - ec2.amazonaws.com
            Action:
              - sts:AssumeRole
      ManagedPolicyArns:
        - arn:aws:iam::aws:policy/AdministratorAccess
  WindowsEc2InstanceProfile:
    Type: AWS::IAM::InstanceProfile
    Properties:
      Roles: 
        - !Ref WindowsEc2IamRole
  
  WindowsUserPassword:
    Type: AWS::SecretsManager::Secret
    DeletionPolicy: Delete
    UpdateReplacePolicy: Delete
    Properties:
      GenerateSecretString:
        SecretStringTemplate: !Sub '{"username": "${Username}"}'
        GenerateStringKey: password
        PasswordLength: 20
        ExcludeCharacters: '"@/\'
        RequireEachIncludedType: true
        IncludeSpace: false
  SecretPlaintext:
    Type: Custom::SecretPlaintextLambda
    Properties:
      ServiceToken: !GetAtt SecretPlaintextLambda.Arn
      ServiceTimeout: 15
      SecretArn: !Ref WindowsUserPassword
  SecretPlaintextLambdaRole:
    Type: AWS::IAM::Role
    Properties:
      AssumeRolePolicyDocument:
        Version: '2012-10-17'
        Statement:
          - Effect: Allow
            Principal:
              Service: !Sub lambda.${AWS::URLSuffix}
            Action: sts:AssumeRole
      ManagedPolicyArns:
        - !Sub arn:aws:iam::aws:policy/service-role/AWSLambdaBasicExecutionRole
      Policies:
        - PolicyName: SecretsManagerPolicy
          PolicyDocument:
            Version: 2012-10-17
            Statement:
              - Effect: Allow
                Action:
                  - secretsmanager:GetSecretValue
                Resource: "*"
  SecretPlaintextLambda:
    Type: AWS::Lambda::Function
    Properties:
      Description: Return the value of the secret
      Handler: index.lambda_handler
      Runtime: python3.13
      MemorySize: 128
      Timeout: 10
      Architectures:
        - arm64
      Role: !GetAtt SecretPlaintextLambdaRole.Arn
      Code:
        ZipFile: |
          import boto3
          import json
          import cfnresponse
          import logging
          logger = logging.getLogger()
          logger.setLevel(logging.INFO)
          def is_valid_json(json_string):
            logger.debug(f'Calling is_valid_json: {json_string}')
            try:
              json.loads(json_string)
              logger.info('Secret is in json format')
              return True
            except json.JSONDecodeError:
              logger.info('Secret is in string format')
              return False
          def lambda_handler(event, context):
            logger.debug(f'event: {event}')
            logger.debug(f'context: {context}')
            try:
              if event['RequestType'] == 'Delete':
                cfnresponse.send(event, context, cfnresponse.SUCCESS, responseData={}, reason='No action to take')
              else:
                resource_properties = event['ResourceProperties']
                secret_name = resource_properties['SecretArn']
                secrets_mgr = boto3.client('secretsmanager')
                logger.info(f'Getting secret from {secret_name}')
                secret = secrets_mgr.get_secret_value(SecretId=secret_name)
                logger.debug(f'secret: {secret}')
                secret_value = secret['SecretString']
                responseData = {}
                if is_valid_json(secret_value):
                    secret_json = json.loads(secret_value)
                    responseData = secret_json
                else:
                    responseData = {'secret': secret_value}
                logger.debug(f'responseData: {responseData}')
                logger.debug(f'type(responseData): {type(responseData)}')
                cfnresponse.send(event, context, cfnresponse.SUCCESS, responseData=responseData, reason='OK', noEcho=True)
            except Exception as e:
              logger.error(e)
              cfnresponse.send(event, context, cfnresponse.FAILED, responseData={}, reason=str(e))

  GomokuPlayerInfo:
    Type: AWS::DynamoDB::Table
    DeletionPolicy: Delete
    UpdateReplacePolicy: Delete
    Properties:
      TableName: GomokuPlayerInfo
      AttributeDefinitions:
        - AttributeName: PlayerName
          AttributeType: S
      KeySchema:
        - AttributeName: PlayerName
          KeyType: HASH
      BillingMode: PAY_PER_REQUEST
      StreamSpecification:
        StreamViewType: NEW_AND_OLD_IMAGES

Outputs:
  GameSourceS3Bucket:
    Value: !Ref GameSourceS3Bucket
    Export:
      Name: GameSourceS3Bucket
  GameLiftBuildRole:
    Value: !GetAtt GameLiftBuildRole.Arn
    Export:
      Name: GameLiftBuildRole
  GomokuGameLiftFleetRole:
    Value: !GetAtt GomokuGameLiftFleetRole.Arn
    Export:
      Name: GomokuGameLiftFleetRole
  SnsTopic:
    Value: !GetAtt SnsTopic.TopicArn
    Export:
      Name: SnsTopic
  WindowsEc2:
    Value: !Ref WindowsEc2
    Export:
      Name: WindowsEc2
  GomokuAPI:
    Value: !Ref GomokuAPI
    Export:
      Name: GomokuAPI
  
  GameRankUpdate:
    Value: !GetAtt GameRankUpdate.Arn
    Export:
      Name: GameRankUpdate

  01GameClientZipFileDownload:
    Value: !Sub https://${GameSourceS3Bucket}.s3.${AWS::Region}.amazonaws.com/client.zip
    # !Sub https://${AWS::Region}.console.aws.amazon.com/s3/object/${GameSourceS3Bucket}?region=${AWS::Region}&bucketType=general&prefix=client.zip
  02GameClientAccess:
    Value: !Sub |
      Computer : ${WindowsEc2.PublicIp} / Username : ${Username} / Password : ${SecretPlaintext.password}
    Description: Connect to the Game Client (Windows) using RDP
CFN_TEMPLATE_EOF

cat <<'WEB_S3_TEMPLATE_EOF' > "${WEB_S3_TEMPLATE_FILE}"
Resources:
  SsmAssociation:
    Type: AWS::SSM::Association
    Properties:
      Name: AWS-RunPowerShellScript
      WaitForSuccessTimeoutSeconds: 120
      Targets:
        - Key: InstanceIds
          Values:
            - !ImportValue WindowsEc2
      Parameters:
        commands: 
          - !Sub 
            - |
              $ErrorActionPreference = "Continue"
              $ProgressPreference = "SilentlyContinue"

              $WorkshopDir = "C:\ProgramData\GameliftWorkshop"
              Set-Location $WorkshopDir\aws-gamelift-sample

              (Get-Content $WorkshopDir\aws-gamelift-sample\web\main.js) -replace 'niop6gw2v0', '${RestAPI}' | Set-Content $WorkshopDir\aws-gamelift-sample\web\main.js
              (Get-Content $WorkshopDir\aws-gamelift-sample\web\main.js) -replace 'us-east-1', '${AWS::Region}' | Set-Content $WorkshopDir\aws-gamelift-sample\web\main.js
              aws s3 cp --recursive $WorkshopDir\aws-gamelift-sample\web\ s3://${WebS3Bucket}
            - RestAPI: !ImportValue GomokuAPI

  WebS3Bucket:
    Type: AWS::S3::Bucket
    DeletionPolicy: Delete
    UpdateReplacePolicy: Delete
    Properties:
      PublicAccessBlockConfiguration:
        BlockPublicAcls: false
        BlockPublicPolicy: false
        IgnorePublicAcls: false
        RestrictPublicBuckets: false
      WebsiteConfiguration:
        IndexDocument: index.html
  
  WebS3BucketPolicy:
    Type: AWS::S3::BucketPolicy
    Properties:
      PolicyDocument:
        Id: WebS3BucketPolicy
        Version: 2012-10-17
        Statement:
          - Effect: Allow
            Principal: "*"
            Action: s3:GetObject
            Resource: !Sub ${WebS3Bucket.Arn}/*
      Bucket: !Ref WebS3Bucket

Outputs:
  03Scoreboard:
    Value: !GetAtt WebS3Bucket.WebsiteURL
    Description: Gomoku Scoreboard URL
WEB_S3_TEMPLATE_EOF

check_stack_status() {
  local stack_name="$1"
  local status rc

  STACK_NEEDS_CREATE=1

  set +e
  status="$(aws cloudformation describe-stacks \
    --stack-name "${stack_name}" \
    --region "${REGION}" \
    --query "Stacks[0].StackStatus" \
    --output text 2>/dev/null)"
  rc=$?
  set -e

  if [ "${rc}" -ne 0 ]; then
    return 0
  fi

  case "${status}" in
    CREATE_COMPLETE|UPDATE_COMPLETE|UPDATE_ROLLBACK_COMPLETE|IMPORT_COMPLETE)
      echo "스택 '${stack_name}'은(는) 이미 '${status}' 상태로 존재합니다. 새로 생성하지 않고 건너뜁니다."
      STACK_NEEDS_CREATE=0
      ;;
    *IN_PROGRESS)
      echo "오류: 스택 '${stack_name}'이(가) 이미 '${status}' 상태로 작업 중입니다. 완료된 후 다시 실행하세요." >&2
      exit 1
      ;;
    *)
      echo "오류: 스택 '${stack_name}'이(가) '${status}' 상태입니다. 재생성하려면 먼저 아래 명령으로 삭제한 뒤 다시 실행하세요." >&2
      echo "  aws cloudformation delete-stack --stack-name ${stack_name} --region ${REGION}" >&2
      exit 1
      ;;
  esac
}

wait_for_stack_create() {
  local stack_name="$1"

  if aws cloudformation wait stack-create-complete --stack-name "${stack_name}" --region "${REGION}"; then
    echo "스택 '${stack_name}' 생성이 완료되었습니다."
    return 0
  fi

  echo "오류: 스택 '${stack_name}' 생성이 실패했거나 시간 초과되었습니다. 실패한 리소스를 확인합니다:" >&2
  aws cloudformation describe-stack-events \
    --stack-name "${stack_name}" \
    --region "${REGION}" \
    --query "StackEvents[?contains(ResourceStatus, 'FAILED')].[LogicalResourceId,ResourceStatusReason]" \
    --output table >&2 || true
  echo "참고: --disable-rollback 옵션으로 생성했기 때문에 실패한 스택과 리소스가 롤백되지 않고 남아 있습니다." >&2
  echo "재생성하려면 먼저 아래 명령으로 스택을 삭제한 뒤 다시 실행하세요." >&2
  echo "  aws cloudformation delete-stack --stack-name ${stack_name} --region ${REGION}" >&2
  echo "자세한 내용은 CloudFormation 콘솔에서 '${stack_name}' 스택의 이벤트 탭을 확인하세요." >&2
  exit 1
}

stack_exists() {
  aws cloudformation describe-stacks \
    --stack-name "$1" \
    --region "${REGION}" >/dev/null 2>&1
}

get_stack_s3_buckets() {
  aws cloudformation list-stack-resources \
    --stack-name "$1" \
    --region "${REGION}" \
    --query "StackResourceSummaries[?ResourceType=='AWS::S3::Bucket'].PhysicalResourceId" \
    --output text
}

empty_and_delete_bucket() {
  local bucket_name="$1"

  if [ -z "${bucket_name}" ] || [ "${bucket_name}" = "None" ]; then
    return 0
  fi

  if ! aws s3api head-bucket --bucket "${bucket_name}" --region "${REGION}" >/dev/null 2>&1; then
    echo "S3 버킷이 이미 존재하지 않으므로 건너뜁니다: ${bucket_name}"
    return 0
  fi

  echo "S3 버킷을 비웁니다: s3://${bucket_name}"
  aws s3 rm "s3://${bucket_name}" --recursive --only-show-errors --region "${REGION}"

  echo "S3 버킷을 삭제합니다: s3://${bucket_name}"
  aws s3 rb "s3://${bucket_name}" --region "${REGION}"
}

delete_stack_and_wait() {
  local stack_name="$1"

  echo "스택 '${stack_name}' 삭제를 요청합니다."
  aws cloudformation delete-stack --stack-name "${stack_name}" --region "${REGION}"

  if aws cloudformation wait stack-delete-complete --stack-name "${stack_name}" --region "${REGION}"; then
    echo "스택 '${stack_name}' 삭제가 완료되었습니다."
    return 0
  fi

  echo "오류: 스택 '${stack_name}' 삭제가 실패했거나 시간 초과되었습니다. CloudFormation 콘솔에서 이벤트를 확인하세요." >&2
  exit 1
}

echo "[3/6] 기존 스택을 확인합니다..."

INIT_STACK_EXISTS=0
WEB_STACK_EXISTS=0
if stack_exists "${STACK_NAME}"; then
  INIT_STACK_EXISTS=1
fi
if stack_exists "${WEB_STACK_NAME}"; then
  WEB_STACK_EXISTS=1
fi

if [ "${INIT_STACK_EXISTS}" -eq 1 ] && [ "${WEB_STACK_EXISTS}" -eq 1 ]; then
  echo "기존 '${STACK_NAME}', '${WEB_STACK_NAME}' 스택이 모두 존재하므로 S3 버킷과 스택을 삭제한 뒤 재생성합니다."

  echo "S3 버킷 비우기 및 삭제를 수행합니다."
  for TARGET_STACK_NAME in "${WEB_STACK_NAME}" "${STACK_NAME}"; do
    STACK_BUCKETS="$(get_stack_s3_buckets "${TARGET_STACK_NAME}")"
    for BUCKET_NAME in ${STACK_BUCKETS}; do
      empty_and_delete_bucket "${BUCKET_NAME}"
    done
  done

  delete_stack_and_wait "${WEB_STACK_NAME}"
  delete_stack_and_wait "${STACK_NAME}"

  INIT_STACK_NEEDS_CREATE=1
  WEB_STACK_NEEDS_CREATE=1
else
  check_stack_status "${STACK_NAME}"
  INIT_STACK_NEEDS_CREATE="${STACK_NEEDS_CREATE}"

  check_stack_status "${WEB_STACK_NAME}"
  WEB_STACK_NEEDS_CREATE="${STACK_NEEDS_CREATE}"
fi

echo "[4/6] 스택 '${STACK_NAME}' 생성을 확인합니다. (리전: ${REGION})"
if [ "${INIT_STACK_NEEDS_CREATE}" -eq 1 ]; then
  aws cloudformation create-stack \
    --stack-name "${STACK_NAME}" \
    --template-body "file://${TEMPLATE_FILE}" \
    --capabilities CAPABILITY_IAM CAPABILITY_AUTO_EXPAND \
    --disable-rollback \
    --region "${REGION}"

  echo "스택 '${STACK_NAME}' 생성이 완료될 때까지 대기합니다. (EC2 / NAT Gateway / Lambda 포함, 최대 30~40분 소요될 수 있습니다)"
  wait_for_stack_create "${STACK_NAME}"
else
  echo "'${STACK_NAME}' 스택이 이미 준비되어 있어 생성과 대기를 건너뜁니다."
fi

echo "[5/6] 스택 '${WEB_STACK_NAME}' 생성을 확인합니다. (리전: ${REGION})"
if [ "${WEB_STACK_NEEDS_CREATE}" -eq 1 ]; then
  # web_s3.yaml 은 init 스택의 Export(WindowsEc2, GomokuAPI)를 ImportValue 로 참조하므로
  # init 스택 생성이 끝난 뒤에 실행해야 합니다.
  aws cloudformation create-stack \
    --stack-name "${WEB_STACK_NAME}" \
    --template-body "file://${WEB_S3_TEMPLATE_FILE}" \
    --disable-rollback \
    --region "${REGION}"

  echo "스택 '${WEB_STACK_NAME}' 생성이 완료될 때까지 대기합니다."
  wait_for_stack_create "${WEB_STACK_NAME}"
else
  echo "'${WEB_STACK_NAME}' 스택이 이미 준비되어 있어 생성과 대기를 건너뜁니다."
fi

echo "[6/6] 스택 출력을 조회합니다."
echo
for OUTPUT_STACK_NAME in "${STACK_NAME}" "${WEB_STACK_NAME}"; do
  echo "[${OUTPUT_STACK_NAME}] 출력(Outputs):"
  aws cloudformation describe-stacks \
    --stack-name "${OUTPUT_STACK_NAME}" \
    --region "${REGION}" \
    --query "Stacks[0].Outputs" \
    --output table
  echo
done
